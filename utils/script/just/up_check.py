#!/usr/bin/env python3
import argparse
import json
import logging
import re
import subprocess
import sys
import time
import unicodedata
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from email.utils import parsedate_to_datetime
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import urlencode
from urllib.request import urlopen

from deploy_diff import (
    ATTRS,
    PACKAGE_ENVS,
    chosen_outputs,
    error_tail,
    name_of,
    store_query,
)
from nix_plan import classify_built, load_derivations, parse_dry_run, strip_store_name

LOG = logging.getLogger(__name__)
LOCK = Path("flake.lock")
INPUT_ARCHES = {
    "nixpkgs-darwin": ("aarch64-darwin",),
    "nixpkgs": ("x86_64-linux", "aarch64-linux", "aarch64-darwin"),
}
HOSTS_EXPR = "builtins.mapAttrs (_: h: { inherit (h) type; system = h.system or null; deploy = h ? deploy; }) (import ./hosts)"
SIZE_RE = re.compile(r"([\d.]+)\s*([KMGT]?i?B)\s+download", re.IGNORECASE)
SIZE_UNITS = {"b": 1, "kib": 1024, "kb": 1000, "mib": 1024**2, "mb": 1000**2, "gib": 1024**3, "gb": 1000**3, "tib": 1024**4, "tb": 1000**4}
PKG_RE = re.compile(r"^(.+?)-(\d[0-9a-zA-Z._+-]*?)(?:-(?:bin|man|info|doc|dev|lib|out|debug))?$")
TAG_RE = re.compile(r"^v?\d+\.\d+")


def run_cmd(*args: str) -> str:
    start = time.monotonic()
    res = subprocess.run(args, check=False, capture_output=True, text=True)
    LOG.debug("%.2fs %s", time.monotonic() - start, " ".join(args))
    if res.returncode:
        LOG.debug("%s", res.stderr)
        raise RuntimeError(error_tail(res.stderr))
    return res.stdout


def pad(text: str, width: int, right: bool = False) -> str:
    w = sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in text)
    gap = " " * max(0, width - w)
    return gap + text if right else text + gap


def fmt_date(ts: int) -> str:
    return datetime.fromtimestamp(ts).astimezone().strftime("%Y-%m-%d")


def parse_bytes(summary: str) -> int:
    m = SIZE_RE.search(summary) if summary else None
    return round(float(m[1]) * SIZE_UNITS[m[2].lower()]) if m else 0


def fmt_bytes(n: int) -> str:
    for limit, unit, scale in ((1024, "B", 1), (1024**2, "KiB", 1024), (1024**3, "MiB", 1024**2)):
        if n < limit:
            return f"{n} B" if scale == 1 else f"{n / scale:.1f} {unit}"
    return f"{n / 1024**3:.1f} GiB"


def lock_node(lock: dict, name: str) -> dict:
    return lock["nodes"][lock["nodes"][lock["root"]]["inputs"][name]]


def override(lock: dict, name: str, rev: str) -> tuple[str, str, str]:
    src = lock_node(lock, name)["locked"]
    return "--override-input", name, f"github:{src['owner']}/{src['repo']}/{rev}"


def fetch_rev(url: str) -> tuple[str, str, str]:
    with urlopen(url + "git-revision", timeout=15) as r:
        rev = r.read().decode().strip()
        if not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError(f"{url} 返回的提交号无效")
        lm = r.headers.get("Last-Modified")
        date = parsedate_to_datetime(lm).astimezone().strftime("%Y-%m-%d") if lm else "-"
        return rev, date, r.url


def revisions(channel: str, limit: int):
    rev, date, url = fetch_rev(f"https://channels.nixos.org/{channel}/")
    yield rev, date
    if limit == 1:
        return
    rel = url.removeprefix("https://releases.nixos.org/")
    m = re.fullmatch(r"(.+-)(\d+)\.(05|11)pre(\d+)\.[0-9a-f]+/git-revision", rel)
    if not m:
        raise ValueError(f"无法识别发布目录 {rel}")
    root, year, month, num = m.groups()
    prev = f"{int(year) - 1}.11" if month == "05" else f"{year}.05"
    dirs = []
    for ver in (f"{year}.{month}", prev):
        params = {"list-type": "2", "prefix": f"{root}{ver}pre", "delimiter": "/"}
        while True:
            with urlopen(f"https://nix-releases.s3.amazonaws.com/?{urlencode(params)}", timeout=15) as r:
                tree = ET.parse(r)
            for p in tree.findall(".//{*}CommonPrefixes/{*}Prefix"):
                dm = re.fullmatch(r"(\d+)\.[0-9a-f]+/", p.text.removeprefix(params["prefix"]))
                if dm and int(dm[1]) < int(num):
                    dirs.append((int(dm[1]), p.text))
            tok = tree.findtext(".//{*}NextContinuationToken")
            if not tok:
                break
            params["continuation-token"] = tok
    for _, d in sorted(dirs, reverse=True)[: limit - 1]:
        r_rev, r_date, _ = fetch_rev(f"https://releases.nixos.org/{d}")
        yield r_rev, r_date


def dry_run(installables: list[str], options: tuple[str, ...] = ()) -> tuple[list[str], int]:
    res = subprocess.run(
        ["nix", "build", "--dry-run", "--no-write-lock-file", "--log-format", "raw", "--no-allow-import-from-derivation", *options, *installables],
        check=False, capture_output=True, text=True,
    )
    if res.returncode:
        raise RuntimeError(error_tail(res.stderr))
    built, _, summary = parse_dry_run(res.stderr)
    return built, parse_bytes(summary)


def eval_arch(arch: str, targets: dict[str, str], options: tuple[str, ...]) -> dict:
    built, total_dl = dry_run(list(targets.values()), options)
    drvs = load_derivations(built)
    if drvs.keys() != set(built):
        raise ValueError("无法读取完整的待构建派生")
    cls = classify_built(drvs)
    cdrv_list = sorted(cls.compile_drvs)
    build_dl, pkgs = 0, []
    if cdrv_list:
        _, build_dl = dry_run([f"{d}^*" for d in cdrv_list])
        head, tail = cdrv_list[:20], cdrv_list[20:]
        with ThreadPoolExecutor(max_workers=min(4, len(head))) as pool:
            sizes = list(pool.map(lambda d: dry_run([f"{d}^*"])[1], head))
        pkgs = sorted(((strip_store_name(d), s) for d, s in zip(head, sizes, strict=True)), key=lambda x: (-x[1], x[0]))
        pkgs.extend((strip_store_name(d), None) for d in tail)
    return {
        "arch": arch, "hosts": sorted(targets), "build_dl": build_dl, "total_dl": total_dl,
        "pkgs": pkgs, "repacks": sorted(strip_store_name(p) for p in cls.repack_drvs),
    }


def scan_input(name: str, lock: dict, by_arch: dict[str, dict[str, str]], limit: int) -> list[dict]:
    node = lock_node(lock, name)
    cur_rev, cur_date = node["locked"]["rev"], fmt_date(node["locked"]["lastModified"])
    arches = [a for a in INPUT_ARCHES[name] if by_arch.get(a)]
    newer = []
    for rev, date in revisions(node["original"]["ref"], limit):
        if rev == cur_rev:
            break
        newer.append((rev, date))
    if not newer:
        print(f"  {name:<15} {cur_date}  {cur_rev[:12]}  已是最新", flush=True)
        return []
    host_total = sum(len(by_arch[a]) for a in arches)
    print(f"  {name:<15} {cur_date}  {cur_rev[:12]}  发现 {len(newer)} 个新发布点，检测 {host_total} 台（{', '.join(arches)}）...", flush=True)
    rows = []
    for idx, (rev, date) in enumerate(newer):
        try:
            plans = [eval_arch(a, by_arch[a], override(lock, name, rev)) for a in arches]
        except (RuntimeError, ValueError) as err:
            print(f"    {date} {rev[:12]}  预检失败  {err}", file=sys.stderr)
            continue
        rows.append({
            "input": name, "rev": rev, "date": date, "idx": idx, "plans": plans,
            "key": (sum(p["build_dl"] for p in plans), sum(p["total_dl"] for p in plans), idx),
        })
    if not rows:
        raise RuntimeError(f"{name} 没有通过预检的发布点")
    return sorted(rows, key=lambda r: r["key"])


def fmt_pkgs(plan: dict, verbose: bool) -> str:
    pkgs, repacks = plan["pkgs"], plan["repacks"]
    if pkgs:
        shown = pkgs if verbose else pkgs[:5]
        s = ", ".join(f"{n} ({fmt_bytes(b)})" if b is not None else n for n, b in shown)
        if not verbose and len(pkgs) > 5:
            s += f", 等 {len(pkgs)} 项"
    else:
        s = "无"
    if repacks:
        shown_r = repacks if verbose else repacks[:3]
        tail = f" 等 {len(repacks)} 项" if not verbose and len(repacks) > 3 else ""
        s += f"（重打包: {', '.join(shown_r)}{tail}）"
    return s


def print_table(results: list[dict], best: dict[str, str], verbose: bool) -> None:
    headers = ("", "input", "发布日期", "hash", "架构（台数）", "编译依赖下载", "总下载量", "引发编译的包")
    rows = [
        ("*" if best.get(r["input"]) == r["rev"] else " ", r["input"], r["date"], r["rev"][:12],
         f"{p['arch']} ({len(p['hosts'])})", fmt_bytes(p["build_dl"]), fmt_bytes(p["total_dl"]), fmt_pkgs(p, verbose))
        for r in results for p in r["plans"]
    ]
    widths = [max(sum(2 if unicodedata.east_asian_width(c) in ("W", "F") else 1 for c in cell) for cell in col) for col in zip(headers, *rows, strict=True)][:7]
    fmt = lambda row: "  ".join(pad(row[i], widths[i], right=(i in (5, 6))) for i in range(7)) + f"  {row[7]}"
    print("\n候选对比（排序：编译依赖下载最少 → 总下载最少 → 日期最新）", flush=True)
    print(fmt(headers), flush=True)
    for row in rows:
        print(fmt(row), flush=True)


def eval_platform_packages(kind: str, extra: tuple[str, ...]) -> dict[str, dict[str, set[str]]]:
    attr, expr = (".#darwinConfigurations", "cs: builtins.mapAttrs (_: v: v.system.drvPath) cs") if kind == "darwin" else (
        ".#nixosConfigurations", "cs: builtins.mapAttrs (_: v: v.config.system.build.toplevel.drvPath) cs"
    )
    drvs = list(json.loads(run_cmd("nix", "eval", "--json", *extra, attr, "--apply", expr)).values())
    if not drvs:
        return {}
    envs = sorted({p for p in store_query("-R", *drvs) if p.endswith(".drv") and name_of(p).removesuffix(".drv") in PACKAGE_ENVS})
    if not envs:
        return {}
    shown = json.loads(run_cmd("nix", "derivation", "show", *envs))
    grouped: dict[str, dict[str, set[str]]] = {}
    for drv_path, info in shown.get("derivations", shown).items():
        env = name_of(drv_path).removesuffix(".drv")
        for path in chosen_outputs(json.dumps({drv_path: info})):
            m = PKG_RE.match(name_of(path))
            pname, ver = (m[1], m[2]) if m else (name_of(path), "")
            grouped.setdefault(env, {}).setdefault(pname, set()).add(ver)
    return grouped


def print_pkg_diff(name: str, hosts: list[str], candidate_lock: Path, verbose: bool) -> None:
    kind = "darwin" if name == "nixpkgs-darwin" else "nixos"
    old_p = eval_platform_packages(kind, ("--no-write-lock-file",))
    new_p = eval_platform_packages(kind, ("--reference-lock-file", str(candidate_lock), "--no-update-lock-file"))
    up, add, rm = set(), set(), set()
    for env in old_p.keys() | new_p.keys():
        om, nm = old_p.get(env, {}), new_p.get(env, {})
        for k in om.keys() & nm.keys():
            if om[k] != nm[k]:
                ov = ",".join(sorted(v for v in om[k] if v)) or "?"
                nv = ",".join(sorted(v for v in nm[k] if v)) or "?"
                up.add(f"{k} {ov}→{nv}")
        add.update(nm.keys() - om.keys())
        rm.update(om.keys() - nm.keys())
    print(f"\n包变更（{name} 全部 {len(hosts)} 台：{', '.join(hosts)}）", flush=True)
    if not (up or add or rm):
        print("  无包版本变化", flush=True)
        return
    for label, items in (("升级", sorted(up)), ("新增", sorted(add)), ("删除", sorted(rm))):
        if items:
            text = "、".join(items if verbose or len(items) <= 20 else items[:20])
            if not verbose and len(items) > 20:
                text += f" 等 {len(items)} 项（加 -v 查看全部）"
            print(f"  {label} ({len(items)})：{text}", flush=True)


def validate(original: bytes, candidate: dict, updates: dict[str, str]) -> None:
    expected = json.loads(original)
    if not updates or not updates.keys() <= INPUT_ARCHES.keys():
        raise ValueError("推荐记录无效，请重新扫描")
    for name, rev in updates.items():
        locked, new = lock_node(expected, name)["locked"], lock_node(candidate, name)["locked"]
        if new["rev"] != rev or not re.fullmatch(r"[0-9a-f]{40}", rev):
            raise ValueError(f"{name} 写入的提交与推荐不符")
        for k in ("rev", "lastModified", "narHash"):
            locked[k] = new[k]
    if candidate != expected:
        raise ValueError("候选锁文件改动了推荐版本以外的字段，请重新扫描")


def build_lock(original: bytes, lock: dict, updates: dict[str, str], target: Path) -> bytes:
    args = ["nix", "flake", "update", *updates]
    for name, rev in updates.items():
        args.extend(override(lock, name, rev))
    run_cmd(*args, "--output-lock-file", str(target))
    data = target.read_bytes()
    validate(original, json.loads(data), updates)
    return data


def other_inputs(lock: dict) -> list[str]:
    root_inputs = lock["nodes"][lock["root"]]["inputs"]
    names = []
    for name, node_id in sorted(root_inputs.items()):
        if name in INPUT_ARCHES:
            continue
        orig = lock["nodes"][node_id].get("original", {})
        if "rev" in orig or TAG_RE.match(orig.get("ref", "")):
            continue
        names.append(name)
    return names


def write_lock_atomic(original: bytes, data: bytes) -> None:
    with TemporaryDirectory(dir=LOCK.parent) as tmp:
        t = Path(tmp) / LOCK.name
        t.write_bytes(data)
        t.chmod(LOCK.stat().st_mode)
        if LOCK.read_bytes() != original:
            raise RuntimeError("flake.lock 已变化，请重新运行")
        t.replace(LOCK)


def update_others() -> None:
    original = LOCK.read_bytes()
    before = json.loads(original)
    targets = other_inputs(before)
    if not targets:
        print("没有需要更新的非底包输入")
        return
    base_revs = {k: lock_node(before, k)["locked"]["rev"] for k in INPUT_ARCHES if k in before["nodes"][before["root"]]["inputs"]}
    print(f"更新非底包输入（{len(targets)} 项）：{', '.join(targets)} ...", flush=True)
    with TemporaryDirectory(dir=LOCK.parent) as tmp:
        staged = Path(tmp) / LOCK.name
        run_cmd("nix", "flake", "update", *targets, "--output-lock-file", str(staged))
        data = staged.read_bytes()
    after = json.loads(data)
    for k, rev in base_revs.items():
        if lock_node(after, k)["locked"]["rev"] != rev:
            raise RuntimeError(f"安全校验失败：底包 {k} 被意外改动")
    changed = [
        (n, lock_node(before, n)["locked"], lock_node(after, n)["locked"])
        for n in targets
        if lock_node(before, n)["locked"].get("rev") != lock_node(after, n)["locked"].get("rev")
    ]
    if not changed:
        print("非底包输入均已是最新")
        return
    write_lock_atomic(original, data)
    for name, ol, nl in changed:
        print(f"  {name:<15} {fmt_date(ol['lastModified'])} ({ol['rev'][:12]}) → {fmt_date(nl['lastModified'])} ({nl['rev'][:12]})")


def resolve_apply_targets(saved: dict, specs: list[str]) -> dict[str, str]:
    choices = saved.get("choices") or {k: [v] for k, v in saved["updates"].items()}
    selected: dict[str, str] = {}
    for spec in specs:
        if spec in saved["updates"]:
            matches = [(spec, saved["updates"][spec])]
        else:
            matches = [(n, r) for n, revs in choices.items() for r in revs if r.startswith(spec)]
        if not matches:
            raise RuntimeError(f"上次扫描结果中找不到匹配 {spec} 的输入或提交")
        if len(matches) > 1:
            raise RuntimeError(f"{spec} 匹配到多个候选：{', '.join(f'{n}:{r[:12]}' for n, r in matches)}")
        n, r = matches[0]
        if n in selected and selected[n] != r:
            raise RuntimeError(f"{n} 同时指定了多个提交，请只选一个")
        selected[n] = r
    return selected


def apply(state: Path, candidate: Path, original: bytes, specs: list[str]) -> None:
    if not state.exists():
        raise RuntimeError("没有完整的预检记录，请先运行 just up-check")
    saved = json.loads(state.read_text())
    if saved["base"] != sha256(original).hexdigest():
        raise RuntimeError("flake.lock 已变化，请重新扫描")
    old_lock = json.loads(original)
    if specs:
        updates = resolve_apply_targets(saved, specs)
        with TemporaryDirectory(dir=state.parent) as tmp:
            data = build_lock(original, old_lock, updates, Path(tmp) / "flake.lock")
    else:
        if not candidate.exists():
            raise RuntimeError("没有完整的预检记录，请先运行 just up-check")
        data = candidate.read_bytes()
        if saved["candidate"] != sha256(data).hexdigest():
            raise RuntimeError("候选锁文件已损坏或过期，请重新扫描")
        updates = saved["updates"]
        validate(original, json.loads(data), updates)
    new_lock = json.loads(data)
    write_lock_atomic(original, data)
    for name, rev in updates.items():
        ol, nl = lock_node(old_lock, name)["locked"], lock_node(new_lock, name)["locked"]
        print(f"{name:<15} {fmt_date(ol['lastModified'])} ({ol['rev'][:12]}) → {fmt_date(nl['lastModified'])} ({rev[:12]})")
    state.unlink(missing_ok=True)
    candidate.unlink(missing_ok=True)
    update_others()
    print("已更新 flake.lock")


def main() -> None:
    parser = argparse.ArgumentParser(prog="just up-check", description="按架构对比官方发布点的编译依赖下载量与总下载量，优先推荐最省流量的提交。")
    parser.add_argument("targets", nargs="*", help="扫描模式：输入名 (nixpkgs / nixpkgs-darwin)；--apply 模式：可选输入名或 hash 前缀")
    parser.add_argument("-n", type=int, help="每个频道最多检查的发布点数，默认 6")
    parser.add_argument("-v", "--verbose", action="store_true", help="显示完整的编译包与升级包清单")
    parser.add_argument("--apply", action="store_true", help="写入上次预检推荐的底包，并自动更新其余非底包输入到最新")
    parser.add_argument("--others", action="store_true", help="只更新非底包输入（排除 nixpkgs 与 nixpkgs-darwin）")
    parser.add_argument("--debug", action="store_true", help="显示命令、耗时和错误详情")
    args = parser.parse_args()
    if args.n is not None and args.n < 1:
        parser.error("-n 必须是正整数")
    if (args.apply or args.others) and args.n:
        parser.error("--apply / --others 不接受 -n")
    if args.others and (args.apply or args.targets):
        parser.error("--others 不能与其他参数混用")
    logging.basicConfig(level=logging.DEBUG if args.debug else logging.WARNING, format="%(message)s")

    if args.others:
        return update_others()

    state = Path(run_cmd("git", "rev-parse", "--git-path", "up-check.json").strip())
    candidate = state.with_suffix(".lock")
    original = LOCK.read_bytes()
    if args.apply:
        return apply(state, candidate, original, args.targets)
    if len(args.targets) > 1 or (args.targets and args.targets[0] not in INPUT_ARCHES):
        parser.error(f"输入名只接受：{' / '.join(INPUT_ARCHES)}")

    state.unlink(missing_ok=True)
    candidate.unlink(missing_ok=True)
    lock = json.loads(original)
    raw_hosts = json.loads(run_cmd("nix", "eval", "--impure", "--json", "--expr", HOSTS_EXPR))
    by_arch: dict[str, dict[str, str]] = {}
    by_kind: dict[str, list[str]] = {"darwin": [], "nixos": []}
    for h, info in raw_hosts.items():
        if info["type"] not in ATTRS or not info["system"]:
            continue
        t = f".#deploy.nodes.{h}.profiles.system.path" if info["deploy"] else ".#" + ATTRS[info["type"]].format(h).removesuffix(".drvPath")
        by_arch.setdefault(info["system"], {})[h] = t
        by_kind[info["type"]].append(h)

    print("当前状态", flush=True)
    names = [args.targets[0]] if args.targets else list(INPUT_ARCHES)
    all_rows, updates, choices = [], {}, {}
    for name in names:
        rows = scan_input(name, lock, by_arch, args.n or 6)
        if rows:
            all_rows.extend(rows)
            updates[name] = rows[0]["rev"]
            choices[name] = [r["rev"] for r in rows]
    if not updates:
        print("\n没有可用更新")
        return

    print_table(all_rows, updates, args.verbose)
    with TemporaryDirectory(dir=state.parent) as tmp:
        staged = Path(tmp) / "flake.lock"
        data = build_lock(original, lock, updates, staged)
        new_lock = json.loads(data)
        print("\n拟更新", flush=True)
        for name, rev in updates.items():
            ol, nl = lock_node(lock, name)["locked"], lock_node(new_lock, name)["locked"]
            days = round((nl["lastModified"] - ol["lastModified"]) / 86400)
            print(f"  {name:<15} {fmt_date(ol['lastModified'])} ({ol['rev'][:12]}) → {fmt_date(nl['lastModified'])} ({rev[:12]})  {'+' if days >= 0 else ''}{days} 天", flush=True)
        for name in updates:
            print_pkg_diff(name, sorted(by_kind["darwin" if name == "nixpkgs-darwin" else "nixos"]), staged, args.verbose)
        if LOCK.read_bytes() != original:
            raise RuntimeError("flake.lock 已变化，请重新扫描")
        staged.replace(candidate)

    state.write_text(json.dumps({"base": sha256(original).hexdigest(), "candidate": sha256(data).hexdigest(), "updates": updates, "choices": choices}))
    print("\n确认后运行 just up-check --apply（会同时更新其余非底包输入；只更其中一个底包：--apply <input名|hash>）")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, ET.ParseError) as error:
        sys.exit(f"up-check: {error}")
