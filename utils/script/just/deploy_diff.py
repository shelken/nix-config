#!/usr/bin/env python3
"""列出各主机部署当前工作区后会变什么（只求值、只读远端，不构建）。

- 新系统：求值得到系统 drv，它的全部依赖 drv 的输出就是新系统会用到的路径
- 旧系统：远端 /run/current-system 及其依赖图
- 旧闭包里在新系统中不再出现的路径就是变化；只列「自己的依赖都没变」的那些，
  外层的 etc、system-units 等只是被它们连带改变
- 包清单取自 system-path / home-manager-path 两个 buildEnv drv 的 chosenOutputs，新旧都读 drv

主机名单：hosts/default.nix 里带 deploy 的主机，排除 deployDiff = false 的

--deploy：未显式指定主机时自动跳过启用 comin 的节点（加 --keep 保留）；检查完后列出需部署的主机，回车确认后按
  deploy.nodes 的 interactiveSudo 分流：免交互非 k3s 主机直接并发部署，交互主机同步在同池按配置并发
  预构建/推送（最多并发 3 台），随后逐台交互激活，最后由 just k8s::deploy 滚动部署 k3s；单机失败不
  阻断其余主机，最后逐项汇总
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

EVAL_JOBS = 3
DEPLOY_JOBS = 3
PROBE_TIMEOUT = 45
SHOW = 12

ATTRS = {
    "nixos": 'nixosConfigurations."{}".config.system.build.toplevel.drvPath',
    "darwin": 'darwinConfigurations."{}".system.drvPath',
}
PACKAGE_ENVS = ("system-path", "home-manager-path")

HOSTS_EXPR = """
builtins.mapAttrs (_: h: {
  inherit (h) type;
  deploy = h ? deploy;
  diff = h.deployDiff or true;
}) (import ./hosts)
"""

K3S_EXPR = "cs: builtins.filter (n: cs.${n}.config.services.k3s.enable) (builtins.attrNames cs)"
COMIN_EXPR = "cs: builtins.filter (n: cs.${n}.config.services.comin.enable or false) (builtins.attrNames cs)"
INTERACTIVE_EXPR = (
    "ns: builtins.filter (n: let p = ns.${n}.profiles.system; "
    "in p.interactiveSudo or ns.${n}.interactiveSudo or false) (builtins.attrNames ns)"
)

PROBE = "readlink /run/current-system && nix-store -q --graph /run/current-system"

HASH = re.compile(r"^(/nix/store/)?[0-9a-z]{32}-")
NODE = re.compile(r'^"([^"]+)" \[label')
EDGE = re.compile(r'^"([^"]+)" -> "([^"]+)"')


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def name_of(path):
    name = HASH.sub("", path)
    return HASH.sub("", name)


def split_name(name):
    m = re.match(r"^(.+?)-(\d[^-]*)(-.*)?$", name)
    if not m:
        return name, ""
    return m.group(1) + (m.group(3) or ""), m.group(2)


def error_tail(stderr):
    lines = [l.strip() for l in stderr.splitlines() if l.strip()]
    starts = [i for i, l in enumerate(lines) if l.startswith("error:")]
    return " ".join(lines[starts[-1]:]) if starts else (lines[-1] if lines else "失败")


def list_hosts(only):
    r = run(["nix", "eval", "--impure", "--json", "--expr", HOSTS_EXPR])
    if r.returncode:
        sys.exit(f"读取 hosts/default.nix 失败：{error_tail(r.stderr)}")
    hosts = json.loads(r.stdout)
    picked = {n: h["type"] for n, h in hosts.items() if h["type"] in ATTRS and h["deploy"] and h["diff"]}
    if only:
        unknown = [n for n in only if n not in picked]
        if unknown:
            sys.exit(f"不检查的主机：{' '.join(unknown)}；可选：{' '.join(sorted(picked))}")
        picked = {n: picked[n] for n in only}
    return picked


def probe(host, control_dir=None):
    first, _, graph = remote(host, PROBE, control_dir=control_dir).partition("\n")
    refs = {}
    for line in graph.splitlines():
        if m := EDGE.match(line):
            target, referrer = m.group(1), m.group(2)
            refs.setdefault(referrer, set()).add(target)
            refs.setdefault(target, set())
        elif m := NODE.match(line):
            refs.setdefault(m.group(1), set())
    current = first.strip()
    return current, {"/nix/store/" + k: {"/nix/store/" + c for c in v} for k, v in refs.items()}


def store_query(*args):
    r = run(["nix-store", "-q", *args])
    if r.returncode:
        raise RuntimeError(error_tail(r.stderr))
    return r.stdout.split()


def chosen_outputs(shown_json):
    shown = json.loads(shown_json)
    packages = set()
    for d in shown.get("derivations", shown).values():
        for chosen in (d.get("structuredAttrs") or {}).get("chosenOutputs", []):
            packages.update(chosen["paths"])
    return packages


def remote(host, script, timeout=PROBE_TIMEOUT, control_dir=None):
    if host is None:
        cmd = ["sh", "-c", script]
    else:
        cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "Compression=yes"]
        if control_dir:
            cmd += [
                "-o", "ControlMaster=auto",
                "-o", "ControlPersist=60",
                "-o", f"ControlPath={control_dir}/%C",
            ]
        cmd += [host, script]
    try:
        r = run(cmd, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"{timeout} 秒内无响应")
    if r.returncode:
        raise RuntimeError(error_tail(r.stderr) if r.stderr.strip() else f"退出码 {r.returncode}")
    return r.stdout


def close_controls(control_dir, hosts):
    for host in hosts:
        try:
            run(["ssh", "-o", f"ControlPath={control_dir}/%C", "-O", "exit", host], timeout=2)
        except subprocess.TimeoutExpired:
            pass


def old_packages(host, old_refs, control_dir=None):
    """旧系统各包环境的包清单 {环境名: 路径集合，同名合并}，以及旧 drv 已被清理的环境名。
    读旧 buildEnv drv 的 chosenOutputs：被同名文件盖住的包、空包不会出现在引用里，只看引用会误报新增。
    NixOS 远端构建，drv 在远端；darwin 在本机构建，drv 在本机。都没有时退回读引用，只用来判断升级"""
    envs = [p for p in old_refs if name_of(p) in PACKAGE_ENVS]
    if not envs:
        return {}, []
    derivers = remote(host, "nix-store -q --deriver " + " ".join(envs), control_dir=control_dir).split()
    packages, missing = {}, []
    for env, deriver in zip(envs, derivers):
        name = name_of(env)
        for where in (host, None):
            try:
                packages.setdefault(name, set()).update(
                    chosen_outputs(
                        remote(where, "nix derivation show " + deriver, control_dir=control_dir if where else None)
                    )
                )
                break
            except RuntimeError:
                continue
        else:
            packages.setdefault(name, set()).update(old_refs[env])
            missing.append(name)
    return packages, missing


def evaluate(host, kind):
    r = run(["nix", "eval", "--raw", ".#" + ATTRS[kind].format(host)])
    if r.returncode:
        raise RuntimeError(error_tail(r.stderr))
    drv = r.stdout.strip()
    requisites = store_query("-R", drv)
    drvs = [p for p in requisites if p.endswith(".drv")]
    # derivation show 不给固定输出 drv 的路径，所以输出路径统一向 nix-store 要
    paths = {p for p in requisites if not p.endswith(".drv")}
    for i in range(0, len(drvs), 2000):
        paths.update(store_query("--outputs", *drvs[i : i + 2000]))
    top = store_query("--outputs", drv)[0]
    envs = [p for p in drvs if name_of(p).removesuffix(".drv") in PACKAGE_ENVS]
    packages = {}
    for env in envs:
        r = run(["nix", "derivation", "show", env])
        if r.returncode:
            raise RuntimeError(error_tail(r.stderr))
        packages.setdefault(name_of(env).removesuffix(".drv"), set()).update(chosen_outputs(r.stdout))
    return top, paths, packages


def by_pname(paths):
    groups = {}
    for p in paths:
        pname, version = split_name(name_of(p))
        groups.setdefault(pname, set()).add(version)
    return groups


def fmt_versions(vs):
    return ",".join(sorted(v for v in vs if v)) or "?"


def package_changes(old_packages, new_packages):
    o, n = by_pname(old_packages), by_pname(new_packages)
    old_paths, new_paths = group_paths(old_packages), group_paths(new_packages)
    upgraded, rebuilt = [], []
    for k in sorted(o.keys() & n.keys()):
        if o[k] != n[k]:
            upgraded.append(f"{k} {fmt_versions(o[k])} → {fmt_versions(n[k])}")
        elif old_paths[k] != new_paths[k]:
            rebuilt.append(k)
    return upgraded, rebuilt, sorted(n.keys() - o.keys()), sorted(o.keys() - n.keys())


def group_paths(paths):
    groups = {}
    for p in paths:
        groups.setdefault(split_name(name_of(p))[0], set()).add(p)
    return groups

DERIVED = re.compile(r"^(system-path|home-manager-(path|applications|fonts))$")


def source_changes(old_refs, new_paths, package_paths):
    changed = {p for p in old_refs if p not in new_paths}
    leaves = [p for p in changed if not (old_refs[p] & changed)]
    new_only = by_pname(new_paths - set(old_refs))
    lines = set()
    for p in leaves:
        name = name_of(p)
        if p in package_paths or DERIVED.match(name):
            continue
        pname, version = split_name(name)
        target = new_only.get(pname)
        if target and version and version not in target:
            lines.add(f"{pname} {version} → {fmt_versions(target)}")
        else:
            lines.add(name)
    return sorted(lines)


def fold(items):
    if len(items) <= SHOW:
        return "、".join(items)
    return "、".join(items[:SHOW]) + f" 等 {len(items)} 项"


def check(host, kind, probe_future, control_dir=None):
    marks = [time.monotonic()]
    top, new_paths, new_packages = evaluate(host, kind)
    marks.append(time.monotonic())
    current, old_refs = probe_future.result()
    marks.append(time.monotonic())
    if top == current:
        return "最新", [], phases(marks)
    old_pkgs, missing = old_packages(host, old_refs, control_dir=control_dir)
    marks.append(time.monotonic())
    upgraded, rebuilt, added, removed = set(), set(), set(), set()
    for env in old_pkgs.keys() | new_packages.keys():
        up, rb, add, rm = package_changes(old_pkgs.get(env, set()), new_packages.get(env, set()))
        upgraded.update(up), rebuilt.update(rb)
        if env not in missing:
            added.update(add), removed.update(rm)
    package_paths = set().union(*old_pkgs.values(), *new_packages.values())
    upgraded, added, removed = sorted(upgraded), sorted(added), sorted(removed)
    sources = sorted(rebuilt | set(source_changes(old_refs, new_paths, package_paths)))
    details = []
    for label, items in (("升级", upgraded), ("新增", added), ("删除", removed), ("改动", sources)):
        if items:
            details.append(f"{label}：{fold(items)}")
    if missing:
        details.append(f"（{'、'.join(missing)} 的旧 drv 已被清理，看不出其中新增或删除了哪些包）")
    return "需部署", details, phases(marks)


def phases(marks):
    labels = ("求值", "等远端", "读旧 drv")
    parts = [f"{label} {b - a:.0f}" for label, a, b in zip(labels, marks, marks[1:])]
    return f"{marks[-1] - marks[0]:.0f}s（{'，'.join(parts)}）"


def diff(hosts):
    start = time.monotonic()
    total, done, counts, outdated = len(hosts), 0, {}, []
    print(f"检查 {total} 台：{' '.join(sorted(hosts))}", flush=True)

    with (
        tempfile.TemporaryDirectory(prefix="dd-", dir="/tmp") as control_dir,
        ThreadPoolExecutor(max_workers=total) as probe_pool,
        ThreadPoolExecutor(max_workers=EVAL_JOBS) as eval_pool,
    ):
        try:
            probes = {h: probe_pool.submit(probe, h, control_dir) for h in hosts}
            futures = {eval_pool.submit(check, h, k, probes[h], control_dir): h for h, k in hosts.items()}
            for future in as_completed(futures):
                host = futures[future]
                done += 1
                try:
                    state, details, took = future.result()
                    head = f"[{done}/{total}] {host}  {state}  {took}"
                    if state == "需部署":
                        outdated.append(host)
                except RuntimeError as error:
                    state, details = ("不可达" if probes[host].done() and probes[host].exception() else "求值失败"), [str(error)[:200]]
                    head = f"[{done}/{total}] {host}  {state}"
                counts[state] = counts.get(state, 0) + 1
                print(head, flush=True)
                for line in details:
                    print(f"    {line}", flush=True)
        finally:
            close_controls(control_dir, hosts)

    summary = "，".join(f"{k} {v}" for k, v in counts.items())
    print(f"共 {total} 台：{summary}；耗时 {time.monotonic() - start:.0f} 秒")
    return outdated


def eval_host_set(attr, expr, label):
    r = run(["nix", "eval", "--json", attr, "--apply", expr])
    if r.returncode:
        sys.exit(f"读取{label}失败：{error_tail(r.stderr)}")
    return set(json.loads(r.stdout))


def deploy_step(name, cmd, output_lock, interactive=False):
    start = time.monotonic()
    if interactive:
        ok = subprocess.run(cmd).returncode == 0
    else:
        with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1) as process:
            for line in process.stdout:
                with output_lock:
                    print(f"[{name}] {line}", end="", flush=True)
            ok = process.wait() == 0
    return ok, time.monotonic() - start


def deploy(hosts):
    k3s = eval_host_set(".#nixosConfigurations", K3S_EXPR, " k3s 节点")
    interactive_set = eval_host_set(".#deploy.nodes", INTERACTIVE_EXPR, " deploy.nodes")
    non_k3s = sorted(h for h in hosts if h not in k3s)
    interactive = [h for h in non_k3s if h in interactive_set]
    parallel = [h for h in non_k3s if h not in interactive_set]
    k3s_nodes = sorted(h for h in hosts if h in k3s)
    k3s_step = ("k3s: " + " ".join(k3s_nodes), ["just", "k8s::deploy", *k3s_nodes]) if k3s_nodes else None
    ordered = parallel + interactive + ([k3s_step[0]] if k3s_step else [])
    deploy_host = os.path.join(os.path.dirname(os.path.abspath(__file__)), "deploy-host.sh")

    print(f"\n待部署 {len(hosts)} 台：最多并发 {DEPLOY_JOBS} 台（免交互直接部署、交互主机并发预构建推送后逐台激活），k3s 滚动部署")
    for name in ordered:
        print(f"  {name}")
    try:
        if input("回车开始部署，输入 n 取消：").strip().lower() == "n":
            return
    except (EOFError, KeyboardInterrupt):
        print()
        return

    results = {}
    prep = {}
    output_lock = threading.Lock()
    if parallel or interactive:
        print(f"\n===== 并发部署 {len(parallel)} 台免交互主机并预热 {len(interactive)} 台交互主机 =====", flush=True)
        with ThreadPoolExecutor(max_workers=DEPLOY_JOBS) as pool:
            futures = {
                pool.submit(deploy_step, h, ["just", "deploy", h], output_lock): ("deploy", h)
                for h in parallel
            }
            for h in interactive:
                futures[pool.submit(deploy_step, f"{h}:prep", [deploy_host, h, "--prep"], output_lock)] = ("prep", h)
            for future in as_completed(futures):
                kind, name = futures[future]
                ok, duration = future.result()
                if kind == "deploy":
                    results[name] = (ok, duration)
                    print(f"[{name}] {'成功' if ok else '失败'}  {duration:.0f}s", flush=True)
                else:
                    prep[name] = (ok, duration)
                    print(f"[{name}] 预热{'完成' if ok else '失败'}  {duration:.0f}s", flush=True)
    for name in interactive:
        prep_ok, prep_dur = prep[name]
        if not prep_ok:
            results[name] = (False, prep_dur)
            continue
        print(f"\n===== 激活 {name} =====", flush=True)
        ok, act_dur = deploy_step(name, ["just", "deploy", name], output_lock, interactive=True)
        results[name] = (ok, prep_dur + act_dur)
    if k3s_step:
        name, cmd = k3s_step
        print(f"\n===== 滚动部署 {name} =====", flush=True)
        results[name] = deploy_step(name, cmd, output_lock)
    print("\n部署结果：")
    for name in ordered:
        ok, duration = results[name]
        print(f"  {name}  {'成功' if ok else '失败'}  {duration:.0f}s")
    if any(not ok for ok, _ in results.values()):
        sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("hosts", nargs="*", help="只检查这些主机，默认全部")
    parser.add_argument("--deploy", action="store_true", help="检查完后部署需部署的主机")
    parser.add_argument("--keep", action="store_true", help="部署时保留启用 comin 的节点，不自动跳过")
    args = parser.parse_args()

    hosts = list_hosts(args.hosts)
    if args.deploy and not args.hosts and not args.keep:
        comin = eval_host_set(".#nixosConfigurations", COMIN_EXPR, " comin 节点")
        skipped = sorted(h for h in hosts if h in comin)
        if skipped:
            print(f"已跳过启用 comin 的节点：{' '.join(skipped)}（如需一起部署，加 --keep）", flush=True)
            hosts = {h: k for h, k in hosts.items() if h not in comin}
    if not hosts:
        print("没有需要检查或部署的主机")
        return
    outdated = diff(hosts)
    if args.deploy and outdated:
        deploy(outdated)


if __name__ == "__main__":
    main()
