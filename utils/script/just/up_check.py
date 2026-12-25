#!/usr/bin/env python3
import argparse
import hashlib
import json
import logging
import re
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from functools import cache
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import urlopen

from deploy_diff import ATTRS, HOSTS_EXPR, error_tail
from nix_plan import TOOLCHAIN_DRV_RE, classify_built, load_derivations, parse_dry_run, strip_store_name

LOCK = Path("flake.lock")
SAMPLES = {"nixpkgs": ("homelab-1", "hk1box"), "nixpkgs-darwin": ("mio",)}
PLATFORM_LABELS = {"nixpkgs-darwin": "Darwin", "nixpkgs": "NixOS"}
S3_BUCKET_URL = "https://nix-releases.s3.amazonaws.com/"


def command(*args):
    start = time.monotonic()
    result = subprocess.run(args, capture_output=True, text=True)
    logging.debug("%.2fs %s", time.monotonic() - start, " ".join(args))
    if result.returncode:
        logging.debug("%s", result.stderr)
        raise RuntimeError(error_tail(result.stderr))
    return result


def fetch_s3_page(prefix, continuation_token=None):
    params = {"list-type": "2", "prefix": prefix, "delimiter": "/"}
    if continuation_token:
        params["continuation-token"] = continuation_token
    with urlopen(f"{S3_BUCKET_URL}?{urlencode(params)}", timeout=15) as response:
        return ET.parse(response).getroot()


def list_release_dirs(prefix, max_index, fetch_page=fetch_s3_page):
    releases = []
    token = None
    while True:
        root = fetch_page(prefix, token)
        for entry in root.findall(".//{*}CommonPrefixes/{*}Prefix"):
            name = entry.text.removeprefix(prefix)
            if re.fullmatch(r"\d+\.[0-9a-f]+/", name):
                index = int(name.split(".")[0])
                if index < max_index:
                    releases.append((index, entry.text))
        if root.findtext(".//{*}IsTruncated") != "true":
            break
        token = root.findtext(".//{*}NextContinuationToken")
        if not token:
            break
    return releases


def revisions(channel, limit):
    with urlopen(f"https://channels.nixos.org/{channel}/git-revision", timeout=15) as response:
        latest = response.read().decode().strip()
        release = response.url.removeprefix("https://releases.nixos.org/").removesuffix("git-revision")
    if not re.fullmatch(r"[0-9a-f]{40}", latest):
        raise ValueError(f"{channel} 返回的提交号无效")
    yield latest
    if limit == 1:
        return

    match = re.fullmatch(r"(.+-)(\d+)\.(05|11)pre(\d+)\.[0-9a-f]+/", release)
    if not match:
        raise ValueError(f"无法识别发布目录 {release}")
    root, year, month, number = match.groups()
    previous = f"{int(year) - 1}.11" if month == "05" else f"{year}.05"
    releases = []
    for version in (f"{year}.{month}", previous):
        releases.extend(list_release_dirs(f"{root}{version}pre", int(number)))
    for _, directory in sorted(releases, reverse=True):
        with urlopen(f"https://releases.nixos.org/{directory}git-revision", timeout=15) as response:
            rev = response.read().decode().strip()
        if not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError(f"{directory} 返回的提交号无效")
        yield rev
        limit -= 1
        if limit == 1:
            return


def targets():
    hosts = json.loads(command("nix", "eval", "--impure", "--json", "--expr", HOSTS_EXPR).stdout)
    groups = {name: {} for name in SAMPLES}
    for name, host in hosts.items():
        kind = host["type"]
        if kind not in ATTRS:
            continue
        target = ".#" + ATTRS[kind].format(name).removesuffix(".drvPath")
        if host["deploy"]:
            target = f".#deploy.nodes.{name}.profiles.system.path"
        key = "nixpkgs-darwin" if kind == "darwin" else "nixpkgs"
        groups[key][name] = target
    return groups


def plan(installables, *options):
    result = command("nix", "build", "--dry-run", "--no-write-lock-file", "--log-format", "raw",
                     "--no-allow-import-from-derivation", *options, *installables)
    built, fetched, summary = parse_dry_run(result.stderr)
    drvs = load_derivations(built)
    if drvs.keys() != set(built):
        raise ValueError("无法读取完整的待构建派生")
    classified = classify_built(drvs)
    return set(classified.compile_drvs), set(classified.repack_drvs), summary or f"下载 {len(fetched)} 个路径"


@cache
def baseline(installables):
    return plan(installables)[0]


def format_names(paths):
    names = sorted(map(strip_store_name, paths))
    return ", ".join(names[:6]) + (" …" if len(names) > 6 else "")


def describe(paths, repacks=()):
    suffix = f"（重打包 {len(repacks)} 项: {format_names(repacks)}）" if repacks else ""
    if not paths:
        return "无新增编译" + suffix
    return f"新增编译 {len(paths)} 项  {format_names(paths)}{suffix}"


def cost(paths):
    heavy = sum(bool(TOOLCHAIN_DRV_RE.match(strip_store_name(path))) for path in paths)
    return heavy, len(paths)


def lock_node(lock, name):
    nodes = lock["nodes"]
    return nodes[nodes[lock["root"]]["inputs"][name]]


def override_url(original_lock, name, rev):
    locked = lock_node(original_lock, name).get("locked") or {}
    if locked.get("type") != "github" or not locked.get("owner") or not locked.get("repo"):
        raise ValueError(f"{name} 的锁定来源不是有效的 GitHub 仓库")
    return f"github:{locked['owner']}/{locked['repo']}/{rev}"


def select(name, original_lock, current, hosts, candidates, cross_hosts=None):
    all_targets = tuple(hosts.values())
    sample = [hosts[host] for host in SAMPLES[name]]
    remaining = [target for host, target in hosts.items() if host not in SAMPLES[name]]
    cross_targets = tuple((cross_hosts or {}).values())
    print(f"{name}  {current[:12]}  优先预检 {' '.join(SAMPLES[name])}", flush=True)
    best = None
    for rev in candidates:
        if rev == current:
            if best is None:
                print("  保留当前版本")
                return current
            break
        options = ("--override-input", name, override_url(original_lock, name, rev))
        try:
            compiled, repacks, _ = plan(sample, *options)
            if best and (remaining or cross_targets) and compiled:
                if cost(compiled - baseline(all_targets)) >= best[0]:
                    print(f"  {rev[:12]}  代表主机的编译成本不低于当前最佳，跳过余下主机", flush=True)
                    continue
            if remaining:
                others, other_repacks, _ = plan(remaining, *options)
                compiled.update(others)
                repacks.update(other_repacks)
            extra = compiled - baseline(all_targets) if compiled else set()
            if best and cross_targets and cost(extra) >= best[0]:
                print(f"  {rev[:12]}  本平台主机的编译成本不低于当前最佳，跳过跨平台主机", flush=True)
                continue
            if cross_targets:
                cross_compiled, cross_repacks, _ = plan(cross_targets, *options)
                repacks.update(cross_repacks)
                if cross_compiled:
                    extra = extra | (cross_compiled - baseline(cross_targets))
        except RuntimeError as error:
            print(f"  {rev[:12]}  预检失败  {error}", file=sys.stderr)
            continue
        print(f"  {rev[:12]}  {describe(extra, repacks)}", flush=True)
        if not extra:
            return rev
        score = cost(extra)
        if best is None or score < best[0]:
            best = score, rev
    if best is None:
        raise RuntimeError(f"{name} 没有通过预检的发布点")
    return best[1]


def validate_candidate_lock(original_lock, candidate_lock, updates):
    if not updates:
        raise ValueError("推荐记录无效，请重新扫描")
    if (
        candidate_lock.get("root") != original_lock.get("root")
        or candidate_lock.get("version") != original_lock.get("version")
    ):
        raise ValueError("候选锁文件结构与原锁不一致")
    orig_nodes = original_lock.get("nodes") or {}
    cand_nodes = candidate_lock.get("nodes") or {}
    if set(cand_nodes.keys()) != set(orig_nodes.keys()):
        raise ValueError("候选锁文件节点集合发生变化")

    root_inputs = orig_nodes[original_lock["root"]]["inputs"]
    expected_nodes = {}
    for name, rev in updates.items():
        if name not in SAMPLES or not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError("推荐记录无效，请重新扫描")
        node_key = root_inputs[name]
        expected_nodes[node_key] = (name, rev)

    for key, orig_node in orig_nodes.items():
        cand_node = cand_nodes[key]
        if key not in expected_nodes:
            if cand_node != orig_node:
                raise ValueError(f"候选锁文件意外修改了输入 {key}")
            continue
        name, rev = expected_nodes[key]
        if {k: v for k, v in cand_node.items() if k != "locked"} != {
            k: v for k, v in orig_node.items() if k != "locked"
        }:
            raise ValueError(f"{name} 的原频道引用或节点属性发生变化")
        orig_locked = orig_node.get("locked") or {}
        cand_locked = cand_node.get("locked") or {}
        for field in ("type", "owner", "repo"):
            if cand_locked.get(field) != orig_locked.get(field):
                raise ValueError(f"{name} 的锁定来源 {field} 发生变化")
        if cand_locked.get("rev") != rev:
            raise ValueError(f"{name} 写入的提交与推荐不符")


def generate_candidate_lock(original_lock, updates, output_path):
    args = ["nix", "flake", "update", *updates.keys()]
    for name, rev in updates.items():
        if name not in SAMPLES or not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError("推荐记录无效，请重新扫描")
        args.extend(["--override-input", name, override_url(original_lock, name, rev)])
    args.extend(["--output-lock-file", str(output_path)])
    command(*args)
    generated = json.loads(output_path.read_text())
    validate_candidate_lock(original_lock, generated, updates)


def check_combination(hosts, original_lock, updates, original, candidate_lock):
    for name, rev in updates.items():
        print(f"{name:<15}  {rev}", flush=True)
    with tempfile.NamedTemporaryFile(dir=candidate_lock.parent, delete=False) as file:
        staged = Path(file.name)
    try:
        generate_candidate_lock(original_lock, updates, staged)
        print("\n组合预检（使用本机 Store 和缓存源）", flush=True)
        extra = set()
        all_repacks = set()
        for key in ("nixpkgs-darwin", "nixpkgs"):
            group = hosts.get(key) or {}
            if not group:
                continue
            installables = tuple(group.values())
            compiled, repacks, download = plan(
                installables, "--reference-lock-file", str(staged), "--no-update-lock-file"
            )
            if compiled:
                extra.update(compiled - baseline(installables))
            all_repacks.update(repacks)
            print(f"  {PLATFORM_LABELS[key]:<7} {len(installables)} 台   {download}", flush=True)
        if extra:
            print(f"\n新增编译  {len(extra)} 项  {format_names(extra)}")
        else:
            print("\n新增编译  0 项")
        if all_repacks:
            print(f"二进制重打包  {len(all_repacks)} 项  {format_names(all_repacks)}")
        if LOCK.read_bytes() != original:
            raise RuntimeError("flake.lock 已变化，请重新扫描")
        staged.replace(candidate_lock)
    except BaseException:
        staged.unlink(missing_ok=True)
        raise


def apply_candidate(state, candidate_lock, original, original_lock, digest):
    if not state.exists() or not candidate_lock.exists():
        raise RuntimeError("没有完整的预检记录，请先运行 just up-check")
    saved = json.loads(state.read_text())
    if saved.get("base") != digest:
        raise RuntimeError("flake.lock 已变化，请重新扫描")
    candidate_bytes = candidate_lock.read_bytes()
    if hashlib.sha256(candidate_bytes).hexdigest() != saved.get("candidate"):
        raise RuntimeError("候选锁文件已损坏或过期，请重新扫描")
    candidate_data = json.loads(candidate_bytes)
    updates = saved.get("updates") or {}
    validate_candidate_lock(original_lock, candidate_data, updates)
    if LOCK.read_bytes() != original:
        raise RuntimeError("flake.lock 已变化，请重新扫描")
    with tempfile.NamedTemporaryFile(dir=LOCK.parent, delete=False) as file:
        target_tmp = Path(file.name)
    try:
        target_tmp.write_bytes(candidate_bytes)
        target_tmp.chmod(LOCK.stat().st_mode)
        target_tmp.replace(LOCK)
    except BaseException:
        target_tmp.unlink(missing_ok=True)
        raise
    for name, rev in updates.items():
        print(f"{name:<15}  {rev}")
    state.unlink(missing_ok=True)
    candidate_lock.unlink(missing_ok=True)
    print("已更新 flake.lock")


def main():
    parser = argparse.ArgumentParser(prog="just up-check", description="从新到旧预检官方发布点，优先选择无新增编译的提交。首次运行可能下载多份 nixpkgs 源码。")
    parser.add_argument("input", nargs="?", choices=SAMPLES, help="默认分别检查两个输入")
    parser.add_argument("-n", type=int, help="每个频道最多检查的发布点数，默认 6")
    parser.add_argument("--apply", action="store_true", help="写入本工作区上次预检通过的候选锁文件")
    parser.add_argument("--debug", action="store_true", help="显示命令、耗时和错误详情")
    args = parser.parse_args()
    if args.n is not None and args.n < 1:
        parser.error("-n 必须是正整数")
    if args.apply and (args.input or args.n):
        parser.error("--apply 只使用上次推荐，不接受输入名或 -n")
    logging.basicConfig(level=logging.DEBUG if args.debug else logging.WARNING, format="%(message)s")
    state = Path(command("git", "rev-parse", "--git-path", "up-check.json").stdout.strip())
    candidate_lock = Path(command("git", "rev-parse", "--git-path", "up-check.lock").stdout.strip())
    original = LOCK.read_bytes()
    digest = hashlib.sha256(original).hexdigest()
    lock = json.loads(original)
    if args.apply:
        apply_candidate(state, candidate_lock, original, lock, digest)
        return

    state.unlink(missing_ok=True)
    candidate_lock.unlink(missing_ok=True)
    hosts = targets()
    updates = {}
    for name in [args.input] if args.input else SAMPLES:
        node = lock_node(lock, name)
        candidates = revisions(node["original"]["ref"], args.n or 6)
        cross_hosts = hosts["nixpkgs-darwin"] if name == "nixpkgs" else None
        rev = select(name, lock, node["locked"]["rev"], hosts[name], candidates, cross_hosts=cross_hosts)
        if rev != node["locked"]["rev"]:
            updates[name] = rev
    if not updates:
        print("没有可用更新")
        return
    check_combination(hosts, lock, updates, original, candidate_lock)
    candidate_digest = hashlib.sha256(candidate_lock.read_bytes()).hexdigest()
    state.write_text(json.dumps({"base": digest, "candidate": candidate_digest, "updates": updates}))
    print("\n确认后运行 just up-check --apply")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, ET.ParseError) as error:
        sys.exit(f"up-check: {error}")
