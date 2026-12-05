from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import time
from datetime import datetime, timezone
from typing import Any

from . import delegate, vm
from .config import Config
from .errors import SbError
from .msb import Msb

NODES_USAGE = """用法:
sb nodes [--node N] [--json]
sb gc [--node N] [--days 7] [--all-repos] [--dry-run] [--json]"""


def _dir_size_bytes(path: str) -> int:
    if not os.path.exists(path):
        return 0
    total = 0
    stack = [path]
    while stack:
        current = stack.pop()
        try:
            with os.scandir(current) as it:
                for entry in it:
                    try:
                        st = entry.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(entry.path)
                    else:
                        total += st.st_size
        except OSError:
            continue
    return total


def _format_bytes(num_bytes: int) -> str:
    value = float(max(0, num_bytes))
    for unit in ("B", "K", "M", "G", "T"):
        if value < 1024.0 or unit == "T":
            if unit == "B":
                return f"{int(value)}B"
            return f"{value:.1f}{unit}"
        value /= 1024.0
    return f"{int(num_bytes)}B"


def _parse_iso_timestamp(raw: Any) -> float | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    text = raw.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()


def _parse_days(raw: str) -> int | float:
    try:
        val = float(raw)
    except ValueError:
        raise SbError(f"参数 --days 需要数字，收到: {raw}") from None
    if val < 0:
        raise SbError(f"参数 --days 不能为负数，收到: {raw}")
    return int(val) if val.is_integer() else val


def _take_opt_value(args: list[str], idx: int, flag: str) -> tuple[str, int]:
    if idx + 1 >= len(args):
        raise SbError(f"参数 {flag} 缺少取值")
    return args[idx + 1], idx + 2


def collect_local_node(cfg: Config, msb: Msb, node_name: str = "local") -> dict[str, Any]:
    vm_data: dict[str, Any] | None = None
    vm_error: str | None = None
    try:
        vm_data = vm.status_data(cfg, msb)
    except (SbError, OSError) as e:
        vm_error = str(e)

    t_root = delegate.tasks_root(cfg)
    tasks_total = 0
    tasks_running = 0
    tasks_failed = 0
    worktrees = 0

    if os.path.isdir(t_root):
        try:
            with os.scandir(t_root) as it:
                for entry in it:
                    if not entry.is_dir(follow_symlinks=False) or not delegate.ID_RE.fullmatch(entry.name):
                        continue
                    tasks_total += 1
                    if os.path.isdir(os.path.join(entry.path, "work")):
                        worktrees += 1
                    meta_path = os.path.join(entry.path, "meta.json")
                    try:
                        with open(meta_path, encoding="utf-8") as f:
                            meta = json.load(f)
                    except (OSError, json.JSONDecodeError):
                        continue
                    status = meta.get("status")
                    if status in ("queued", "running"):
                        tasks_running += 1
                    elif status == "failed":
                        tasks_failed += 1
        except OSError:
            pass

    repos_root = os.path.join(cfg.delegate_root_dir, "repos")
    return {
        "node": node_name,
        "reachable": True,
        "vm": vm_data,
        "vm_error": vm_error,
        "delegate": {
            "root_dir": cfg.delegate_root_dir,
            "tasks_total": tasks_total,
            "tasks_running": tasks_running,
            "tasks_failed": tasks_failed,
            "worktrees": worktrees,
        },
        "disk": {
            "tasks_bytes": _dir_size_bytes(t_root),
            "repos_bytes": _dir_size_bytes(repos_root),
            "msb_home_bytes": _dir_size_bytes(cfg.msb_home),
            "mise_layer_bytes": _dir_size_bytes(cfg.mise_host_dir),
        },
    }


def _query_remote_node(node: str) -> dict[str, Any]:
    try:
        r = delegate.run_remote_sb(node, ["_node", "status"], ssh_options=("-o", "ConnectTimeout=5"))
    except SbError as e:
        return {"node": node, "reachable": False, "error": str(e)}
    if r.returncode != 0:
        detail = (r.stderr or r.stdout).strip() or f"退出码 {r.returncode}"
        return {"node": node, "reachable": False, "error": detail}
    try:
        data = json.loads(r.stdout)
    except json.JSONDecodeError as e:
        return {"node": node, "reachable": False, "error": f"无效 JSON: {e}"}
    data["node"] = node
    data["reachable"] = True
    return data


def _format_table(headers: list[str], rows: list[list[str]]) -> str:
    widths = [len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], len(cell))
    lines = ["  ".join(h.ljust(widths[i]) for i, h in enumerate(headers)).rstrip()]
    for row in rows:
        lines.append("  ".join(cell.ljust(widths[i]) for i, cell in enumerate(row)).rstrip())
    return "\n".join(lines)


def _find_bare_repos(repos_root: str) -> list[str]:
    if not os.path.isdir(repos_root):
        return []
    found: list[str] = []
    stack = [repos_root]
    while stack:
        current = stack.pop()
        try:
            with os.scandir(current) as it:
                for entry in it:
                    if not entry.is_dir(follow_symlinks=False):
                        continue
                    if entry.name.endswith(".git"):
                        found.append(entry.path)
                    else:
                        stack.append(entry.path)
        except OSError:
            continue
    found.sort()
    return found


def gc_local(
    cfg: Config,
    *,
    days: int | float = 7,
    all_repos: bool = False,
    dry_run: bool = False,
    node_name: str = "local",
) -> dict[str, Any]:
    now = time.time()
    max_age_s = float(days) * 86400.0
    t_root = delegate.tasks_root(cfg)
    repos_root = os.path.join(cfg.delegate_root_dir, "repos")

    removed_tasks: list[str] = []
    removed_repos: list[str] = []
    reclaimed_bytes = 0
    referenced_repos: set[str] = set()

    if os.path.isdir(t_root):
        entries = sorted(os.scandir(t_root), key=lambda e: e.name)
        for entry in entries:
            if not entry.is_dir(follow_symlinks=False) or not delegate.ID_RE.fullmatch(entry.name):
                continue
            task_id = entry.name
            task_dir = entry.path
            meta_path = os.path.join(task_dir, "meta.json")
            meta: dict[str, Any] = {}
            if os.path.isfile(meta_path):
                try:
                    with open(meta_path, encoding="utf-8") as f:
                        meta = json.load(f)
                except (OSError, json.JSONDecodeError):
                    meta = {}

            status = meta.get("status")
            repo_url = meta.get("repo")
            owner_repo = meta.get("owner_repo")
            bare_path = (
                delegate.repo_cache_path(cfg.delegate_root_dir, str(repo_url), owner_repo)
                if isinstance(repo_url, str) and repo_url
                else None
            )

            if status in ("queued", "running"):
                if bare_path:
                    referenced_repos.add(os.path.realpath(bare_path))
                continue

            ts = _parse_iso_timestamp(meta.get("finished_at"))
            if ts is None:
                ts = _parse_iso_timestamp(meta.get("created_at"))
            if ts is None:
                try:
                    ts = os.path.getmtime(task_dir)
                except OSError:
                    ts = now

            eligible = (days == 0) or ((now - ts) > max_age_s)
            if not eligible:
                if bare_path:
                    referenced_repos.add(os.path.realpath(bare_path))
                continue

            reclaimed_bytes += _dir_size_bytes(task_dir)
            removed_tasks.append(task_id)

            if not dry_run:
                work_dir = os.path.join(task_dir, "work")
                if os.path.isdir(work_dir) and bare_path and os.path.isdir(bare_path):
                    subprocess.run(
                        ["git", "-C", bare_path, "worktree", "remove", "--force", work_dir],
                        capture_output=True,
                        text=True,
                    )
                    branch = meta.get("branch")
                    if isinstance(branch, str) and branch:
                        subprocess.run(
                            ["git", "-C", bare_path, "branch", "-D", branch],
                            capture_output=True,
                            text=True,
                        )
                shutil.rmtree(task_dir)

    bare_repos = _find_bare_repos(repos_root)
    for bare_path in bare_repos:
        if not dry_run:
            subprocess.run(["git", "-C", bare_path, "worktree", "prune"], capture_output=True, text=True)

    if all_repos:
        for bare_path in bare_repos:
            if os.path.realpath(bare_path) in referenced_repos:
                continue
            repo_size = _dir_size_bytes(bare_path)
            lock_path = f"{bare_path}.lock"
            if os.path.isfile(lock_path):
                try:
                    repo_size += os.path.getsize(lock_path)
                except OSError:
                    pass
            reclaimed_bytes += repo_size
            removed_repos.append(os.path.relpath(bare_path, repos_root))
            if not dry_run:
                shutil.rmtree(bare_path)
                if os.path.exists(lock_path):
                    try:
                        os.unlink(lock_path)
                    except OSError:
                        pass

    return {
        "node": node_name,
        "dry_run": dry_run,
        "days": days,
        "removed_tasks": removed_tasks,
        "removed_repos": removed_repos,
        "reclaimed_bytes": reclaimed_bytes,
    }


def cmd_nodes(cfg: Config, msb: Msb, args: list[str]) -> int:
    target_node: str | None = None
    as_json = False
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(NODES_USAGE)
            return 0
        if a == "--node":
            target_node, i = _take_opt_value(args, i, a)
        elif a == "--json":
            as_json = True
            i += 1
        else:
            raise SbError(f"未知参数: {a}")

    if target_node is not None:
        targets = [target_node]
    else:
        local_name = delegate.local_short_hostname()
        targets = ["local"]
        seen = {"local", local_name}
        for n in cfg.delegate_nodes:
            if n not in seen:
                targets.append(n)
                seen.add(n)

    results: list[dict[str, Any]] = []
    for n in targets:
        if delegate.is_local_node(n):
            results.append(collect_local_node(cfg, msb, node_name=n))
        else:
            results.append(_query_remote_node(n))

    if as_json:
        print(json.dumps(results, ensure_ascii=False, indent=2))
        return 0

    rows: list[list[str]] = []
    for item in results:
        name = str(item.get("node") or "-")
        if not item.get("reachable"):
            rows.append([name, "no", "-", "-", "-", "-", "-", "-"])
            if item.get("error"):
                print(f"[sb] 节点 {name} 不可达: {item['error']}", file=sys.stderr)
            continue
        vm_info = item.get("vm")
        if isinstance(vm_info, dict):
            vm_status = str(vm_info.get("status") or "-")
            cpus = str(vm_info.get("cpus") or "-")
            memory = str(vm_info.get("memory") or "-")
            spec = f"{cpus}c/{memory}" if cpus != "-" or memory != "-" else "-"
            ctx = str(vm_info.get("busy_label") or "-")
        else:
            vm_status = "error"
            spec = "-"
            ctx = "-"
        d_info = item.get("delegate") or {}
        tasks_col = f"{d_info.get('tasks_running', 0)}/{d_info.get('tasks_total', 0)}"
        disk = item.get("disk") or {}
        delegate_disk = _format_bytes(int(disk.get("tasks_bytes", 0)) + int(disk.get("repos_bytes", 0)))
        vm_disk = _format_bytes(int(disk.get("msb_home_bytes", 0)) + int(disk.get("mise_layer_bytes", 0)))
        rows.append([name, "yes", vm_status, spec, ctx, tasks_col, delegate_disk, vm_disk])

    print(_format_table(["NODE", "REACHABLE", "VM", "SPEC", "CTX", "TASKS(RUN/ALL)", "DELEGATE_DISK", "VM_DISK"], rows))
    return 0


def cmd_gc(cfg: Config, msb: Msb, args: list[str]) -> int:
    node = "local"
    days: int | float = 7
    all_repos = False
    dry_run = False
    as_json = False
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(NODES_USAGE)
            return 0
        if a == "--node":
            node, i = _take_opt_value(args, i, a)
        elif a == "--days":
            raw, i = _take_opt_value(args, i, a)
            days = _parse_days(raw)
        elif a == "--all-repos":
            all_repos = True
            i += 1
        elif a == "--dry-run":
            dry_run = True
            i += 1
        elif a == "--json":
            as_json = True
            i += 1
        else:
            raise SbError(f"未知参数: {a}")

    if delegate.is_local_node(node):
        summary = gc_local(cfg, days=days, all_repos=all_repos, dry_run=dry_run, node_name=node)
    else:
        remote_args = ["_node", "gc", "--days", str(days)]
        if all_repos:
            remote_args.append("--all-repos")
        if dry_run:
            remote_args.append("--dry-run")
        r = delegate.run_remote_sb(node, remote_args)
        if r.returncode != 0:
            detail = (r.stderr or r.stdout).strip() or f"退出码 {r.returncode}"
            raise SbError(f"节点 {node} 执行 gc 失败: {detail}")
        try:
            summary = json.loads(r.stdout)
        except json.JSONDecodeError as e:
            raise SbError(f"节点 {node} 返回了无效 JSON: {e}") from None
        summary["node"] = node

    if as_json:
        print(json.dumps(summary, ensure_ascii=False, indent=2))
        return 0

    prefix = "[dry-run] " if summary["dry_run"] else ""
    print(
        f"{prefix}节点 {summary['node']} 清理汇总 (保留 {summary['days']} 天内任务): "
        f"任务 {len(summary['removed_tasks'])} 个, 仓库缓存 {len(summary['removed_repos'])} 个, "
        f"预计释放 {_format_bytes(int(summary['reclaimed_bytes']))}"
        if summary["dry_run"]
        else f"{prefix}节点 {summary['node']} 清理完成 (保留 {summary['days']} 天内任务): "
        f"任务 {len(summary['removed_tasks'])} 个, 仓库缓存 {len(summary['removed_repos'])} 个, "
        f"释放 {_format_bytes(int(summary['reclaimed_bytes']))}"
    )
    if summary["removed_tasks"]:
        print("任务: " + ", ".join(summary["removed_tasks"]))
    if summary["removed_repos"]:
        print("仓库: " + ", ".join(summary["removed_repos"]))
    return 0


def cmd_internal(cfg: Config, msb: Msb, args: list[str]) -> int:
    if not args:
        raise SbError("缺少内部子命令")
    sub, rest = args[0], args[1:]
    if sub == "status":
        print(json.dumps(collect_local_node(cfg, msb, node_name=delegate.local_short_hostname()), ensure_ascii=False))
        return 0
    if sub == "gc":
        days: int | float = 7
        all_repos = False
        dry_run = False
        i = 0
        while i < len(rest):
            a = rest[i]
            if a == "--days":
                raw, i = _take_opt_value(rest, i, a)
                days = _parse_days(raw)
            elif a == "--all-repos":
                all_repos = True
                i += 1
            elif a == "--dry-run":
                dry_run = True
                i += 1
            else:
                raise SbError(f"未知参数: {a}")
        summary = gc_local(
            cfg,
            days=days,
            all_repos=all_repos,
            dry_run=dry_run,
            node_name=delegate.local_short_hostname(),
        )
        print(json.dumps(summary, ensure_ascii=False))
        return 0
    raise SbError(f"未知内部子命令: _node {sub}")
