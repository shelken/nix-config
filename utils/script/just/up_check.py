#!/usr/bin/env python3
import argparse
import json
import logging
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from functools import cache
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import urlencode
from urllib.request import urlopen

from deploy_diff import ATTRS, HOSTS_EXPR, error_tail
from nix_plan import TOOLCHAIN_DRV_RE, classify_built, load_derivations, parse_dry_run, strip_store_name

LOCK = Path("flake.lock")
SAMPLES = {"nixpkgs": ("homelab-1", "hk1box"), "nixpkgs-darwin": ("mio",)}


def command(*args):
    start = time.monotonic()
    result = subprocess.run(args, capture_output=True, text=True)
    logging.debug("%.2fs %s", time.monotonic() - start, " ".join(args))
    if result.returncode:
        logging.debug("%s", result.stderr)
        raise RuntimeError(error_tail(result.stderr))
    return result


def release_dirs(prefix, latest):
    params = {"list-type": "2", "prefix": prefix, "delimiter": "/"}
    while True:
        with urlopen(f"https://nix-releases.s3.amazonaws.com/?{urlencode(params)}", timeout=15) as response:
            root = ET.parse(response)
        for entry in root.findall(".//{*}CommonPrefixes/{*}Prefix"):
            match = re.fullmatch(r"(\d+)\.[0-9a-f]+/", entry.text.removeprefix(prefix))
            if match and int(match[1]) < latest:
                yield int(match[1]), entry.text
        token = root.findtext(".//{*}NextContinuationToken")
        if not token:
            return
        params["continuation-token"] = token


def revision(url):
    with urlopen(url + "git-revision", timeout=15) as response:
        rev = response.read().decode().strip()
        if not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError(f"{url} 返回的提交号无效")
        return rev, response.url


def revisions(channel, limit):
    latest, url = revision(f"https://channels.nixos.org/{channel}/")
    yield latest
    if limit == 1:
        return
    release = url.removeprefix("https://releases.nixos.org/")
    match = re.fullmatch(r"(.+-)(\d+)\.(05|11)pre(\d+)\.[0-9a-f]+/git-revision", release)
    if not match:
        raise ValueError(f"无法识别发布目录 {release}")
    root, year, month, number = match.groups()
    previous = f"{int(year) - 1}.11" if month == "05" else f"{year}.05"
    dirs = []
    for version in (f"{year}.{month}", previous):
        dirs.extend(release_dirs(f"{root}{version}pre", int(number)))
    for _, directory in sorted(dirs, reverse=True)[:limit - 1]:
        rev, _ = revision(f"https://releases.nixos.org/{directory}")
        yield rev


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
        groups["nixpkgs-darwin" if kind == "darwin" else "nixpkgs"][name] = target
    return groups


def plan(targets, *options):
    result = command("nix", "build", "--dry-run", "--no-write-lock-file", "--log-format", "raw",
                     "--no-allow-import-from-derivation", *options, *targets)
    built, fetched, summary = parse_dry_run(result.stderr)
    drvs = load_derivations(built)
    if drvs.keys() != set(built):
        raise ValueError("无法读取完整的待构建派生")
    classified = classify_built(drvs)
    return set(classified.compile_drvs), classified.repack_drvs, summary or f"下载 {len(fetched)} 个路径"


@cache
def baseline(targets):
    return plan(targets)[0]


def names(paths):
    items = sorted(map(strip_store_name, paths))
    return ", ".join(items[:6]) + (" …" if len(items) > 6 else "")


def evaluate(batches, options, cutoff=None):
    extra, repacks = set(), set()
    score = (0, 0)
    for label, batch, platform in batches:
        if not batch:
            continue
        if cutoff and score >= cutoff:
            return score, "编译成本不低于当前最佳，跳过剩余批次"
        compiled, packed, download = plan(batch, *options)
        if label:
            print(f"  {label:<7} {len(batch)} 台   {download}", flush=True)
        repacks.update(packed)
        if not compiled:
            continue
        extra.update(compiled - baseline(platform))
        heavy = sum(bool(TOOLCHAIN_DRV_RE.match(strip_store_name(path))) for path in extra)
        score = heavy, len(extra)
    text = f"新增编译 {len(extra)} 项  {names(extra)}" if extra else "无新增编译"
    if repacks:
        text += f"（重打包 {len(repacks)} 项  {names(repacks)}）"
    return score, text


def lock_node(lock, name):
    nodes = lock["nodes"]
    return nodes[nodes[lock["root"]]["inputs"][name]]


def override(lock, name, rev):
    source = lock_node(lock, name)["locked"]
    return "--override-input", name, f"github:{source['owner']}/{source['repo']}/{rev}"


def select(name, lock, groups, candidates):
    current = lock_node(lock, name)["locked"]["rev"]
    hosts = groups[name]
    platform = tuple(hosts.values())
    sample = tuple(hosts[h] for h in SAMPLES[name])
    remaining = tuple(t for t in platform if t not in sample)
    batches = [(None, sample, platform), (None, remaining, platform)]
    if name == "nixpkgs":
        darwin = tuple(groups["nixpkgs-darwin"].values())
        batches.append((None, darwin, darwin))
    print(f"{name}  {current[:12]}  优先预检 {' '.join(SAMPLES[name])}", flush=True)
    best_score = best_rev = None
    for rev in candidates:
        if rev == current:
            return best_rev or current
        try:
            score, text = evaluate(batches, override(lock, name, rev), best_score)
        except RuntimeError as error:
            print(f"  {rev[:12]}  预检失败  {error}", file=sys.stderr)
            continue
        print(f"  {rev[:12]}  {text}", flush=True)
        if score == (0, 0):
            return rev
        if best_score is None or score < best_score:
            best_score, best_rev = score, rev
    if not best_rev:
        raise RuntimeError(f"{name} 没有通过预检的发布点")
    return best_rev


def validate(original, candidate, updates):
    expected = json.loads(original)
    if not updates or not updates.keys() <= SAMPLES.keys():
        raise ValueError("推荐记录无效，请重新扫描")
    for name, rev in updates.items():
        locked = lock_node(expected, name)["locked"]
        new = lock_node(candidate, name)["locked"]
        if new["rev"] != rev or not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError(f"{name} 写入的提交与推荐不符")
        for key in ("rev", "lastModified", "narHash"):
            locked[key] = new[key]
    if candidate != expected:
        raise ValueError("候选锁文件改动了推荐版本以外的字段，请重新扫描")


def preview(original, lock, updates, groups, candidate):
    args = ["nix", "flake", "update", *updates]
    for name, rev in updates.items():
        print(f"{name:<15}  {rev}", flush=True)
        args.extend(override(lock, name, rev))
    command(*args, "--output-lock-file", str(candidate))
    data = candidate.read_bytes()
    validate(original, json.loads(data), updates)
    print("\n组合预检（使用本机 Store 和缓存源）", flush=True)
    darwin = tuple(groups["nixpkgs-darwin"].values())
    linux = tuple(groups["nixpkgs"].values())
    batches = [("Darwin", darwin, darwin), ("NixOS", linux, linux)]
    _, text = evaluate(batches, ("--reference-lock-file", str(candidate), "--no-update-lock-file"))
    print(text)
    return sha256(data).hexdigest()


def apply(state, candidate, original):
    if not state.exists() or not candidate.exists():
        raise RuntimeError("没有完整的预检记录，请先运行 just up-check")
    saved = json.loads(state.read_text())
    if saved["base"] != sha256(original).hexdigest():
        raise RuntimeError("flake.lock 已变化，请重新扫描")
    data = candidate.read_bytes()
    if saved["candidate"] != sha256(data).hexdigest():
        raise RuntimeError("候选锁文件已损坏或过期，请重新扫描")
    validate(original, json.loads(data), saved["updates"])
    with TemporaryDirectory(dir=LOCK.parent) as tmp:
        target = Path(tmp) / LOCK.name
        target.write_bytes(data)
        target.chmod(LOCK.stat().st_mode)
        if LOCK.read_bytes() != original:
            raise RuntimeError("flake.lock 已变化，请重新扫描")
        target.replace(LOCK)
    for name, rev in saved["updates"].items():
        print(f"{name:<15}  {rev}")
    state.unlink(missing_ok=True)
    candidate.unlink(missing_ok=True)
    print("已更新 flake.lock")


def main():
    parser = argparse.ArgumentParser(prog="just up-check", description="从新到旧预检官方发布点。首次运行可能下载多份 nixpkgs 源码。")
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
    candidate = state.with_suffix(".lock")
    original = LOCK.read_bytes()
    if args.apply:
        return apply(state, candidate, original)

    state.unlink(missing_ok=True)
    candidate.unlink(missing_ok=True)
    lock = json.loads(original)
    groups = targets()
    updates = {}
    for name in [args.input] if args.input else SAMPLES:
        node = lock_node(lock, name)
        candidates = revisions(node["original"]["ref"], args.n or 6)
        rev = select(name, lock, groups, candidates)
        if rev != node["locked"]["rev"]:
            updates[name] = rev
    if not updates:
        print("没有可用更新")
        return
    with TemporaryDirectory(dir=state.parent) as tmp:
        staged = Path(tmp) / "flake.lock"
        digest = preview(original, lock, updates, groups, staged)
        if LOCK.read_bytes() != original:
            raise RuntimeError("flake.lock 已变化，请重新扫描")
        staged.replace(candidate)
    state.write_text(json.dumps({"base": sha256(original).hexdigest(), "candidate": digest, "updates": updates}))
    print("确认后运行 just up-check --apply")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, ET.ParseError) as error:
        sys.exit(f"up-check: {error}")
