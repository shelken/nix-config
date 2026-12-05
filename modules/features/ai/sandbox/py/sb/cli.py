from __future__ import annotations

import json
import os
import secrets
import signal
import subprocess
import sys
import time

from . import approvals, delegate, mise_mirror, nodes, sync, vm
from .config import VM_NAME, Config
from .errors import SbError
from .msb import Msb
from .plan import Plan, resolve_plan

USAGE = """用法:
sb up                创建或启动主 VM (sb-main)，已运行且上限一致则复用，上限变化且空闲则重建
sb down              停止主 VM
sb rm [--force]       删除主 VM，保留数据卷；有运行中上下文时拒绝，--force 强制删除
sb sync              补齐沙箱内的 mise 工具与 OMP 插件 (幂等，只装缺失项；宿主写锁串行化)
sb status            查看主 VM 状态、规格、能力上限指纹一致性与缺失工具
sb plan [--json]     显示当前项目解析后的授权：挂载、导入、放行的私网目标与批准状态
sb trust             批准当前项目的 .sandbox.yaml (内容哈希变了要重新批准)
sb run [-t] CMD…     在当前项目执行上下文内运行命令 (TTY 自适应)
sb shell             进入当前项目执行上下文的交互式 Bash shell
sb delegate …        向节点委派后台沙箱任务 (run / wait / ls / log)
sb nodes [--json]    查看本机与远端节点的 VM、委派任务与磁盘占用
sb gc [--dry-run]    清理节点上过期的委派任务与未引用仓库缓存"""


def _plan(cfg: Config) -> Plan:
    return resolve_plan(os.getcwd(), cfg.ceiling, cfg.home)


def up(cfg: Config, msb: Msb, args: list[str]) -> int:
    vm.ensure(cfg, msb)
    return 0


def down(cfg: Config, msb: Msb, args: list[str]) -> int:
    with vm.lifecycle_lock(cfg, "停止"):
        print(f"[sb] 正在停止主 VM {VM_NAME}...", file=sys.stderr)
        return msb.run("stop", VM_NAME, *args)


def rm(cfg: Config, msb: Msb, args: list[str]) -> int:
    force = any(a in ("--force", "-f") for a in args)
    rest = [a for a in args if a not in ("--force", "-f")]
    with vm.lifecycle_lock(cfg, "删除"):
        if not force:
            try:
                n = vm.count_contexts(cfg, msb)
            except vm.BusyQueryError as e:
                raise SbError(f"无法确认主 VM {VM_NAME} 是否有上下文在运行，拒绝删除。原因: {e}") from None
            if n > 0:
                raise SbError(f"主 VM {VM_NAME} 有 {n} 个上下文在运行，拒绝删除。可用 sb rm --force 强制")
        print(f"[sb] 正在删除主 VM {VM_NAME} (保留数据卷)...", file=sys.stderr)
        return msb.run("rm", "--force", VM_NAME, *rest)


def status(cfg: Config, msb: Msb, args: list[str]) -> int:
    print(vm.status_report(cfg, msb))
    return 0


def plan(cfg: Config, msb: Msb, args: list[str]) -> int:
    p = _plan(cfg)
    if args[:1] in (["--json"], ["-j"]):
        print(json.dumps({**p.to_dict(), "approval": approvals.state(cfg, p.project_root)}, ensure_ascii=False, indent=2))
    else:
        print(approvals.render(cfg, p))
    return 0


def trust(cfg: Config, msb: Msb, args: list[str]) -> int:
    p = _plan(cfg)
    if not os.path.isfile(os.path.join(p.project_root, ".sandbox.yaml")):
        print(f"[sb] {p.project_root} 没有 .sandbox.yaml，不需要批准")
        return 0
    h = approvals.approve(cfg, p.project_root)
    print(approvals.render(cfg, p))
    print(f"[+] 已批准 {p.project_root}/.sandbox.yaml ({h[:12]})")
    return 0


def sync_cmd(cfg: Config, msb: Msb, args: list[str]) -> int:
    if args:
        raise SbError("sb sync 不接受参数")
    vm.ensure_running(cfg, msb)
    print(f"[sb] 正在沙箱 {VM_NAME} 内执行工具与插件补齐 (sb sync)...", file=sys.stderr)
    return sync.run_locked(cfg, msb)


def run(cfg: Config, msb: Msb, args: list[str]) -> int:
    if sys.stdin.isatty() and sys.stdout.isatty():
        terminal = ["-t"]
    elif sys.stdin.isatty():
        terminal = ["--stream", "--no-stdin"]
    else:
        terminal = ["--stream"]
    while args:
        if args[0] == "-t":
            terminal, args = ["-t"], args[1:]
        elif args[0] == "--":
            args = args[1:]
            break
        else:
            break
    if not args:
        raise SbError("sb run 需要提供待执行的命令。示例: sb run git status")

    cwd = os.getcwd()
    p = _plan(cfg)
    if approvals.state(cfg, p.project_root) == "unapproved":
        raise SbError(f"{p.project_root}/.sandbox.yaml 未批准，或批准后已变更。先执行 sb plan 查看授权内容，确认后执行 sb trust")
    _snapshot(cfg)
    ctx_id = f"ctx_{int(time.time())}_{secrets.randbits(64)}"

    vm.ensure(cfg, msb)

    if p.imports:
        _stage_imports(cfg, msb, ctx_id, p)

    # msb exec 只给 pty 设 TERM，不转发 COLORTERM；缺了它 pi/omp 会把主题降级成 256 色，与宿主出现色差
    if terminal == ["-t"] and os.environ.get("COLORTERM"):
        terminal += ["-e", f"COLORTERM={os.environ['COLORTERM']}"]

    # Ctrl-C 会发给整个前台进程组，让子进程自己处理并把退出码传回来，父进程只是不抛 KeyboardInterrupt。
    # 用空处理函数而不是 SIG_IGN：忽略的信号会被 exec 继承，子进程就再也停不下来
    old = signal.signal(signal.SIGINT, lambda *_: None)
    try:
        return msb.run("exec", VM_NAME, *terminal, *mise_mirror.exec_env_args(cfg), "--", "bash", cfg.launcher, ctx_id, p.to_json(), cwd, *args)
    finally:
        signal.signal(signal.SIGINT, old)


def _snapshot(cfg: Config) -> None:
    if not cfg.snapshot_cmd:
        return
    try:
        r = subprocess.run(cfg.snapshot_cmd, capture_output=True, text=True)
        err = "" if r.returncode == 0 else (r.stderr or r.stdout).strip() or f"退出码 {r.returncode}"
    except OSError as e:
        err = str(e)
    if err:
        print(f"[sb] 警告: 本地快照失败，本次没有误删兜底: {err}", file=sys.stderr)


def _stage_imports(cfg: Config, msb: Msb, ctx_id: str, p: Plan) -> None:
    guest_dir = f"{cfg.guest_contexts_dir}/{ctx_id}"
    stages = sorted({i.stage for i in p.imports})
    try:
        msb.must(
            "exec", VM_NAME, "--", "bash", "-c", 'mkdir -p "${@:2}" && touch "$1"', "_",
            f"{guest_dir}/starting", *[f"{guest_dir}/imports/{s}" for s in stages],
        )  # fmt: skip
        for imp in p.imports:
            msb.must("copy", imp.src, f"{VM_NAME}:{guest_dir}/imports/{imp.stage}/{imp.target.rsplit('/', 1)[-1]}", to_stderr=True)
        msb.must("exec", VM_NAME, "--", "chmod", "-R", "u+rwX,go-rwx", f"{guest_dir}/imports")
    except BaseException:
        msb.capture("exec", VM_NAME, "--", "rm", "-rf", guest_dir)
        raise


COMMANDS = {
    "up": up,
    "down": down,
    "rm": rm,
    "status": status,
    "plan": plan,
    "trust": trust,
    "sync": sync_cmd,
    "run": run,
    "delegate": delegate.cmd_delegate,
    "nodes": nodes.cmd_nodes,
    "gc": nodes.cmd_gc,
    "_delegate": delegate.cmd_internal,
    "_node": nodes.cmd_internal,
}


def main(argv: list[str]) -> int:
    cmd, args = (argv[0], argv[1:]) if argv else ("", [])
    if cmd in ("-h", "--help", "help"):
        print(USAGE)
        return 0
    if cmd == "shell":
        cmd, args = "run", ["-t", "bash", *args]
    if cmd not in COMMANDS:
        print(USAGE)
        return 1
    try:
        cfg = Config.load()
        return COMMANDS[cmd](cfg, Msb(cfg), args)
    except SbError as e:
        print(f"[-] 错误: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
