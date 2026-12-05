from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
import shlex
import shutil
import socket
import subprocess
import sys
import time
import traceback
from datetime import datetime, timezone
from typing import Any, Callable

from .config import Config
from .errors import SbError
from .locks import LockTimeout, flock
from .msb import Msb

ID_RE = re.compile(r"^[0-9]{8}-[0-9]{6}-[0-9a-f]{4}$")
GITHUB_REPO_RE = re.compile(
    r"^(?:git@github\.com:|ssh://git@github\.com/|https://github\.com/)([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$"
)
TERMINAL_STATUSES = frozenset({"pr_opened", "completed", "failed"})
REMOTE_PATH_EXPORT = (
    'export PATH="$HOME/.nix-profile/bin:/etc/profiles/per-user/$USER/bin:'
    '/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:'
    '$HOME/.local/share/mise/shims:$PATH"'
)

DELEGATE_USAGE = """用法:
sb delegate run [选项] ("任务描述" | -f 文件|-)
  --node N        执行节点（默认配置 defaultNode，传 local 在本机运行）
  --repo URL      仓库地址（默认当前目录 origin）
  --base 分支     基准分支（默认当前分支）
  --branch 分支   任务分支名（默认 delegate/<id>）
  --agent A       执行的 Agent：pi | omp（默认 pi）
  --mode M        交付模式：pr | report（默认 pr）
  --wait          阻塞等待任务进入终态
  --timeout S     等待超时秒数（默认 1800）
  --interval S    轮询间隔秒数（默认 3）
  --json          以 JSON 输出结果
sb delegate wait <id> [--node N] [--timeout S] [--interval S] [--json]
sb delegate ls [--node N] [--json]
sb delegate log <id> [--node N] [--json]"""


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def generate_task_id() -> str:
    return f"{datetime.now(timezone.utc).strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"


def validate_task_id(task_id: str) -> str:
    if not ID_RE.fullmatch(task_id):
        raise SbError(f"非法任务 ID: {task_id}")
    return task_id


def local_short_hostname() -> str:
    return socket.gethostname().split(".")[0]


def is_local_node(node: str) -> bool:
    return node == "local" or node == local_short_hostname()


def remote_sb_command(sb_args: list[str]) -> str:
    quoted = " ".join(shlex.quote(a) for a in sb_args)
    return f"{REMOTE_PATH_EXPORT}; exec sb {quoted}"


def run_remote_sb(
    node: str,
    sb_args: list[str],
    *,
    input_text: str | None = None,
    ssh_options: tuple[str, ...] = (),
) -> subprocess.CompletedProcess[str]:
    cmd = ["ssh", "-o", "BatchMode=yes", *ssh_options, node, remote_sb_command(sb_args)]
    try:
        return subprocess.run(cmd, input=input_text, capture_output=True, text=True)
    except OSError as e:
        raise SbError(f"无法执行 ssh 连接节点 {node}: {e}") from None


def normalize_repo(url: str, mode: str) -> tuple[str, str | None]:
    raw = url.strip()
    m = GITHUB_REPO_RE.fullmatch(raw)
    if m:
        owner, repo = m.group(1), m.group(2)
        if owner in (".", "..") or repo in (".", ".."):
            raise SbError(f"非法仓库地址: {url}")
        owner_repo = f"{owner}/{repo}"
        return f"https://github.com/{owner_repo}.git", owner_repo
    if mode == "pr":
        raise SbError(f"pr 模式仅支持 GitHub 仓库，当前地址: {url}")
    if not raw:
        raise SbError("仓库地址不能为空")
    return raw, None


def repo_cache_path(root_dir: str, repo: str, owner_repo: str | None) -> str:
    if owner_repo:
        owner, name = owner_repo.split("/", 1)
        return os.path.join(root_dir, "repos", "github.com", owner, f"{name}.git")
    digest = hashlib.sha256(repo.encode("utf-8")).hexdigest()[:16]
    return os.path.join(root_dir, "repos", "other", f"{digest}.git")


def tasks_root(cfg: Config) -> str:
    return os.path.join(cfg.delegate_root_dir, "tasks")


def task_dir_path(cfg: Config, task_id: str) -> str:
    validate_task_id(task_id)
    return os.path.join(tasks_root(cfg), task_id)


def _write_json_atomic(path: str, data: dict[str, Any]) -> None:
    tmp_path = f"{path}.tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(tmp_path, path)


def _read_meta(path: str) -> dict[str, Any]:
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _read_text_if_exists(path: str) -> str:
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except FileNotFoundError:
        return ""


def _build_prompt(task_text: str, mode: str, base: str, branch: str) -> str:
    body = task_text.rstrip()
    if mode == "pr":
        footer = (
            "委派执行约定（PR 模式）：\n"
            f"- 当前位于从 `{base}` 切出的分支 `{branch}`，只需在当前分支完成修改并执行 `git commit`。\n"
            "- 不要执行 `git push`，也不要自行创建 PR，外层脚本会在你结束后推送并打开 PR。\n"
            "- 最终回答请简洁总结改动内容与验证结果，该内容将直接作为 PR 正文。"
        )
    else:
        footer = (
            "委派执行约定（只读报告模式）：\n"
            "- 本任务以只读报告交付，不需要提交或推送代码改动。\n"
            "- 最终回答将作为报告全文返回给调用方，请直接输出清晰、结构化的结论。"
        )
    return f"{body}\n\n---\n{footer}\n"


def _extract_pr_title(prompt_text: str) -> str:
    for line in prompt_text.splitlines():
        cleaned = line.strip()
        if cleaned:
            return cleaned[:70]
    return "Delegated task"


def _take_opt_value(args: list[str], idx: int, flag: str) -> tuple[str, int]:
    if idx + 1 >= len(args):
        raise SbError(f"参数 {flag} 缺少取值")
    return args[idx + 1], idx + 2


def _parse_positive_float(raw: str, flag: str) -> float:
    try:
        val = float(raw)
    except ValueError:
        raise SbError(f"参数 {flag} 需要数字，收到: {raw}") from None
    if val <= 0:
        raise SbError(f"参数 {flag} 必须大于 0，收到: {raw}")
    return val


def _git_capture(args: list[str], cwd: str | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)


def _derive_local_repo() -> str:
    r = _git_capture(["config", "--get", "remote.origin.url"])
    if r.returncode != 0 or not r.stdout.strip():
        raise SbError("当前目录不是 Git 仓库或未配置 origin 远程，请用 --repo 指定")
    return r.stdout.strip()


def _derive_local_base() -> str:
    r = _git_capture(["symbolic-ref", "--short", "HEAD"])
    if r.returncode != 0 or not r.stdout.strip():
        raise SbError("当前目录处于 detached HEAD 或无法识别分支，请用 --base 指定基准分支")
    return r.stdout.strip()


def _check_base_pushed(base: str) -> None:
    local_ref = f"refs/heads/{base}"
    has_local = _git_capture(["rev-parse", "--verify", "-q", local_ref]).returncode == 0
    if has_local:
        upstream = _git_capture(["rev-parse", "--abbrev-ref", f"{base}@{{u}}"])
        if upstream.returncode != 0:
            raise SbError(f"分支 {base} 没有上游，节点拿不到它。请先执行: git push -u origin {base}")
        ahead_res = _git_capture(["rev-list", "--count", f"{base}@{{u}}..{local_ref}"])
        if ahead_res.returncode != 0:
            raise SbError(f"无法检查分支 {base} 与上游的提交差异: {ahead_res.stderr.strip()}")
        ahead = int(ahead_res.stdout.strip() or "0")
        if ahead > 0:
            raise SbError(f"分支 {base} 有 {ahead} 个未推送提交，节点拿不到它们。请先执行: git push")
        return

    remote_ref = f"refs/remotes/origin/{base}"
    if _git_capture(["rev-parse", "--verify", "-q", remote_ref]).returncode != 0:
        raise SbError(f"找不到基准分支 {base}（本地分支与 origin/{base} 均不存在）")


def _dispatch_payload(cfg: Config, payload: dict[str, Any]) -> dict[str, Any]:
    task_id = validate_task_id(str(payload["id"]))
    mode = str(payload["mode"])
    if mode not in ("pr", "report"):
        raise SbError(f"不支持的交付模式: {mode}")
    agent = str(payload["agent"])
    if agent not in ("pi", "omp"):
        raise SbError(f"不支持的 Agent: {agent}")
    task_text = str(payload["task"])
    if not task_text.strip():
        raise SbError("任务描述不能为空")

    tdir = task_dir_path(cfg, task_id)
    if os.path.exists(tdir):
        raise SbError(f"任务目录已存在: {task_id}")
    os.makedirs(tdir, exist_ok=True)

    meta = {
        "id": task_id,
        "node": str(payload["node"]),
        "mode": mode,
        "repo": str(payload["repo"]),
        "owner_repo": payload.get("owner_repo"),
        "base": str(payload["base"]),
        "branch": str(payload["branch"]),
        "agent": agent,
        "status": "queued",
        "reason": None,
        "agent_rc": None,
        "pr_url": None,
        "created_at": utc_now_iso(),
        "started_at": None,
        "finished_at": None,
        "timings": {"fetch_s": None, "agent_s": None, "deliver_s": None},
    }
    prompt_path = os.path.join(tdir, "prompt.md")
    with open(prompt_path, "w", encoding="utf-8") as f:
        f.write(_build_prompt(task_text, mode, meta["base"], meta["branch"]))
    _write_json_atomic(os.path.join(tdir, "meta.json"), meta)

    worker_cmd = [sys.executable, "-P", "-m", "sb", "_delegate", "worker", task_id]
    if sys.platform == "darwin" and os.path.isfile("/usr/bin/caffeinate") and os.access("/usr/bin/caffeinate", os.X_OK):
        worker_cmd = ["/usr/bin/caffeinate", "-i", *worker_cmd]

    log_path = os.path.join(tdir, "log")
    with open(log_path, "ab") as log_f:
        subprocess.Popen(
            worker_cmd,
            stdin=subprocess.DEVNULL,
            stdout=log_f,
            stderr=log_f,
            start_new_session=True,
            env=os.environ.copy(),
        )
    return meta


def _run_worker(cfg: Config, msb: Msb, task_id: str) -> int:
    tdir = task_dir_path(cfg, task_id)
    meta_path = os.path.join(tdir, "meta.json")
    if not os.path.isfile(meta_path):
        raise SbError(f"任务不存在: {task_id}")
    meta = _read_meta(meta_path)
    log_path = os.path.join(tdir, "log")

    def log_line(msg: str) -> None:
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(f"[{utc_now_iso()}] {msg}\n")

    def save_meta() -> None:
        _write_json_atomic(meta_path, meta)

    finished = False

    def finish(status: str, reason: str | None = None, pr_url: str | None = None) -> int:
        nonlocal finished
        meta["status"] = status
        meta["reason"] = reason
        if pr_url is not None:
            meta["pr_url"] = pr_url
        meta["finished_at"] = utc_now_iso()
        save_meta()
        finished = True
        log_line(f"finish status={status} reason={reason or '-'} pr_url={pr_url or '-'}")
        return 0 if status in ("pr_opened", "completed") else 1

    def run_logged(cmd: list[str], cwd: str | None = None) -> subprocess.CompletedProcess[str]:
        res = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
        if res.stdout:
            log_line(f"cmd={' '.join(cmd)} stdout:\n{res.stdout.rstrip()}")
        if res.stderr:
            log_line(f"cmd={' '.join(cmd)} stderr:\n{res.stderr.rstrip()}")
        return res

    def cleanup_worktree(bare_path: str, work_dir: str, branch: str) -> None:
        r1 = run_logged(["git", "-C", bare_path, "worktree", "remove", "--force", work_dir])
        if r1.returncode != 0:
            log_line(f"warn: worktree remove failed (rc={r1.returncode})")
        r2 = run_logged(["git", "-C", bare_path, "branch", "-D", branch])
        if r2.returncode != 0:
            log_line(f"warn: branch delete failed (rc={r2.returncode})")

    meta["status"] = "running"
    meta["started_at"] = utc_now_iso()
    save_meta()
    log_line(f"worker start id={task_id} mode={meta['mode']} agent={meta['agent']} repo={meta['repo']}")

    try:
        if not shutil.which("git"):
            log_line("missing git")
            return finish("failed", "env_missing")
        try:
            _ = msb.bin
        except SbError as e:
            log_line(f"missing msb: {e}")
            return finish("failed", "env_missing")
        if meta["mode"] == "pr" and not shutil.which("gh"):
            log_line("missing gh")
            return finish("failed", "env_missing")

        bare_path = repo_cache_path(cfg.delegate_root_dir, meta["repo"], meta.get("owner_repo"))
        lock_path = f"{bare_path}.lock"
        work_dir = os.path.join(tdir, "work")
        base = meta["base"]
        branch = meta["branch"]

        t_fetch = time.monotonic()
        try:
            os.makedirs(os.path.dirname(bare_path), exist_ok=True)
            with flock(lock_path, 300):
                if not os.path.isdir(bare_path):
                    r_clone = run_logged(["git", "clone", "--bare", meta["repo"], bare_path])
                    if r_clone.returncode != 0:
                        return finish("failed", "fetch_failed")
                    r_cfg = run_logged(
                        ["git", "-C", bare_path, "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*"]
                    )
                    if r_cfg.returncode != 0:
                        return finish("failed", "fetch_failed")
                r_fetch = run_logged(["git", "-C", bare_path, "fetch", "--prune", "origin"])
                if r_fetch.returncode != 0:
                    return finish("failed", "fetch_failed")
                r_base = run_logged(["git", "-C", bare_path, "rev-parse", "--verify", "-q", f"refs/remotes/origin/{base}"])
                if r_base.returncode != 0:
                    return finish("failed", "base_missing")
                r_wt = run_logged(
                    ["git", "-C", bare_path, "worktree", "add", "--no-track", "-b", branch, work_dir, f"origin/{base}"]
                )
                if r_wt.returncode != 0:
                    return finish("failed", "fetch_failed")
        except LockTimeout:
            log_line(f"repo lock timeout: {lock_path}")
            return finish("failed", "fetch_failed")
        finally:
            meta["timings"]["fetch_s"] = round(time.monotonic() - t_fetch, 3)
            save_meta()

        prompt_text = _read_text_if_exists(os.path.join(tdir, "prompt.md"))
        output_path = os.path.join(tdir, "output.md")
        t_agent = time.monotonic()
        with open(output_path, "wb") as out_f, open(log_path, "ab") as err_f:
            agent_proc = subprocess.run(
                [sys.executable, "-P", "-m", "sb", "run", meta["agent"], "-p", prompt_text],
                cwd=work_dir,
                stdin=subprocess.DEVNULL,
                stdout=out_f,
                stderr=err_f,
                env=os.environ.copy(),
            )
        meta["agent_rc"] = agent_proc.returncode
        meta["timings"]["agent_s"] = round(time.monotonic() - t_agent, 3)
        save_meta()
        log_line(f"agent finished rc={agent_proc.returncode}")

        t_deliver = time.monotonic()
        try:
            if meta["mode"] == "report":
                cleanup_worktree(bare_path, work_dir, branch)
                meta["timings"]["deliver_s"] = round(time.monotonic() - t_deliver, 3)
                if agent_proc.returncode != 0:
                    return finish("failed", "agent_failed")
                return finish("completed")

            cur_branch = run_logged(["git", "-C", work_dir, "rev-parse", "--abbrev-ref", "HEAD"]).stdout.strip()
            if cur_branch != branch:
                log_line(f"warn: HEAD is on {cur_branch!r}, expected {branch!r}")
            remote_branch = run_logged(["git", "-C", bare_path, "show-ref", "--verify", "--quiet", f"refs/remotes/origin/{branch}"])
            if remote_branch.returncode == 0:
                log_line(f"warn: remote branch origin/{branch} already exists")

            rev_count_res = run_logged(["git", "-C", work_dir, "rev-list", "--count", f"origin/{base}..HEAD"])
            commit_count = int(rev_count_res.stdout.strip() or "0") if rev_count_res.returncode == 0 else 0
            if commit_count <= 0:
                meta["timings"]["deliver_s"] = round(time.monotonic() - t_deliver, 3)
                return finish("failed", "agent_failed" if agent_proc.returncode != 0 else "no_commits")

            r_push = run_logged(["git", "-C", work_dir, "push", "origin", branch])
            if r_push.returncode != 0:
                meta["timings"]["deliver_s"] = round(time.monotonic() - t_deliver, 3)
                return finish("failed", "push_failed")

            title = _extract_pr_title(prompt_text)
            output_text = _read_text_if_exists(output_path).strip()
            body_path = os.path.join(tdir, "pr-body.md")
            body_parts = [output_text] if output_text else []
            body_parts.append(
                f"---\n- Task ID: `{task_id}`\n- Node: `{meta['node']}`\n- Agent: `{meta['agent']}`\n"
                f"- Base: `{base}`\n- Branch: `{branch}`"
            )
            with open(body_path, "w", encoding="utf-8") as f:
                f.write("\n\n".join(body_parts) + "\n")

            r_pr = run_logged(
                [
                    "gh",
                    "pr",
                    "create",
                    "-R",
                    str(meta["owner_repo"]),
                    "--base",
                    base,
                    "--head",
                    branch,
                    "--title",
                    title,
                    "--body-file",
                    body_path,
                ],
                cwd=work_dir,
            )
            if r_pr.returncode != 0:
                meta["timings"]["deliver_s"] = round(time.monotonic() - t_deliver, 3)
                return finish("failed", "pr_failed")

            pr_lines = [ln.strip() for ln in r_pr.stdout.splitlines() if ln.strip()]
            pr_url = pr_lines[-1] if pr_lines else ""
            cleanup_worktree(bare_path, work_dir, branch)
            meta["timings"]["deliver_s"] = round(time.monotonic() - t_deliver, 3)
            return finish("pr_opened", pr_url=pr_url)
        finally:
            if meta["timings"]["deliver_s"] is None:
                meta["timings"]["deliver_s"] = round(time.monotonic() - t_deliver, 3)
    except BaseException:
        log_line("unhandled worker exception:\n" + traceback.format_exc())
        raise
    finally:
        if not finished:
            meta["status"] = "failed"
            meta["reason"] = "worker_crashed"
            meta["finished_at"] = utc_now_iso()
            save_meta()


def _list_local_tasks(cfg: Config) -> list[dict[str, Any]]:
    root = tasks_root(cfg)
    if not os.path.isdir(root):
        return []
    items: list[dict[str, Any]] = []
    for entry in os.scandir(root):
        if not entry.is_dir() or not ID_RE.fullmatch(entry.name):
            continue
        meta_path = os.path.join(entry.path, "meta.json")
        if not os.path.isfile(meta_path):
            continue
        try:
            items.append(_read_meta(meta_path))
        except (OSError, json.JSONDecodeError):
            continue
    items.sort(key=lambda m: (str(m.get("created_at") or ""), str(m.get("id") or "")), reverse=True)
    return items


def _read_local_log(cfg: Config, task_id: str) -> dict[str, Any]:
    tdir = task_dir_path(cfg, task_id)
    meta_path = os.path.join(tdir, "meta.json")
    if not os.path.isfile(meta_path):
        raise SbError(f"任务不存在: {task_id}")
    return {
        "meta": _read_meta(meta_path),
        "output": _read_text_if_exists(os.path.join(tdir, "output.md")),
        "log": _read_text_if_exists(os.path.join(tdir, "log")),
    }


def _wait_local_task(cfg: Config, task_id: str, timeout_s: float, interval_s: float) -> dict[str, Any]:
    tdir = task_dir_path(cfg, task_id)
    meta_path = os.path.join(tdir, "meta.json")
    if not os.path.isfile(meta_path):
        raise SbError(f"任务不存在: {task_id}")
    deadline = time.monotonic() + timeout_s
    while True:
        meta = _read_meta(meta_path)
        if meta.get("status") in TERMINAL_STATUSES:
            return {
                "meta": meta,
                "output": _read_text_if_exists(os.path.join(tdir, "output.md")),
            }
        if time.monotonic() >= deadline:
            raise SbError(f"等待任务 {task_id} 超时 ({timeout_s}s)，当前状态: {meta.get('status')}")
        remaining = deadline - time.monotonic()
        time.sleep(min(interval_s, max(0.05, remaining)))


def _format_table(headers: list[str], rows: list[list[str]]) -> str:
    widths = [len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], len(cell))
    lines = ["  ".join(h.ljust(widths[i]) for i, h in enumerate(headers)).rstrip()]
    for row in rows:
        lines.append("  ".join(cell.ljust(widths[i]) for i, cell in enumerate(row)).rstrip())
    return "\n".join(lines)


def _fetch_remote_json(
    node: str,
    sb_args: list[str],
    *,
    input_text: str | None = None,
    ssh_options: tuple[str, ...] = (),
) -> Any:
    r = run_remote_sb(node, sb_args, input_text=input_text, ssh_options=ssh_options)
    if r.returncode != 0:
        detail = (r.stderr or r.stdout).strip() or f"退出码 {r.returncode}"
        raise SbError(f"节点 {node} 执行失败: {detail}")
    try:
        return json.loads(r.stdout)
    except json.JSONDecodeError as e:
        raise SbError(f"节点 {node} 返回了无效 JSON: {e}") from None


def _do_wait(
    cfg: Config,
    node: str,
    task_id: str,
    *,
    timeout_s: float,
    interval_s: float,
    as_json: bool,
) -> int:
    validate_task_id(task_id)
    if is_local_node(node):
        result = _wait_local_task(cfg, task_id, timeout_s, interval_s)
    else:
        result = _fetch_remote_json(
            node,
            ["_delegate", "wait", task_id, "--timeout", str(timeout_s), "--interval", str(interval_s)],
            ssh_options=("-o", "ServerAliveInterval=30"),
        )
    meta = result["meta"]
    output = result.get("output") or ""
    if as_json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        status = meta.get("status")
        summary = f"任务 {task_id}: status={status}"
        if meta.get("pr_url"):
            summary += f" pr={meta['pr_url']}"
        elif meta.get("reason"):
            summary += f" reason={meta['reason']}"
        print(summary)
        if meta.get("mode") == "report" and status == "completed" and output.strip():
            print(output.rstrip())
    return 0 if meta.get("status") in ("pr_opened", "completed") else 1


def _cmd_run(cfg: Config, args: list[str]) -> int:
    node = cfg.delegate_default_node
    repo_opt: str | None = None
    base_opt: str | None = None
    branch_opt: str | None = None
    agent = "pi"
    mode = "pr"
    wait_flag = False
    timeout_s = 1800.0
    interval_s = 3.0
    as_json = False
    file_opt: str | None = None
    positionals: list[str] = []

    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-h", "--help"):
            print(DELEGATE_USAGE)
            return 0
        if a == "--node":
            node, i = _take_opt_value(args, i, a)
        elif a == "--repo":
            repo_opt, i = _take_opt_value(args, i, a)
        elif a == "--base":
            base_opt, i = _take_opt_value(args, i, a)
        elif a == "--branch":
            branch_opt, i = _take_opt_value(args, i, a)
        elif a == "--agent":
            agent, i = _take_opt_value(args, i, a)
        elif a == "--mode":
            mode, i = _take_opt_value(args, i, a)
        elif a == "--wait":
            wait_flag = True
            i += 1
        elif a == "--timeout":
            raw, i = _take_opt_value(args, i, a)
            timeout_s = _parse_positive_float(raw, a)
        elif a == "--interval":
            raw, i = _take_opt_value(args, i, a)
            interval_s = _parse_positive_float(raw, a)
        elif a == "--json":
            as_json = True
            i += 1
        elif a in ("-f", "--file"):
            file_opt, i = _take_opt_value(args, i, a)
        elif a == "--":
            positionals.extend(args[i + 1 :])
            break
        elif a.startswith("-"):
            raise SbError(f"未知参数: {a}")
        else:
            positionals.append(a)
            i += 1

    if len(positionals) > 1:
        raise SbError("只能提供一个任务描述位置参数")
    if positionals and file_opt is not None:
        raise SbError("任务描述文本与 -f 不能同时指定")
    if not positionals and file_opt is None:
        raise SbError("必须提供任务描述文本或使用 -f 指定文件")

    if file_opt is not None:
        if file_opt == "-":
            task_text = sys.stdin.read()
        else:
            try:
                with open(file_opt, encoding="utf-8") as f:
                    task_text = f.read()
            except OSError as e:
                raise SbError(f"无法读取任务文件 {file_opt}: {e.strerror}") from None
    else:
        task_text = positionals[0]

    if not task_text.strip():
        raise SbError("任务描述不能为空")
    if agent not in ("pi", "omp"):
        raise SbError(f"不支持的 --agent: {agent}（仅支持 pi 或 omp）")
    if mode not in ("pr", "report"):
        raise SbError(f"不支持的 --mode: {mode}（仅支持 pr 或 report）")

    auto_repo = repo_opt is None
    raw_repo = _derive_local_repo() if auto_repo else str(repo_opt)
    norm_repo, owner_repo = normalize_repo(raw_repo, mode)
    base = base_opt if base_opt is not None else _derive_local_base()

    if auto_repo:
        _check_base_pushed(base)

    task_id = generate_task_id()
    branch = branch_opt or f"delegate/{task_id}"
    payload = {
        "id": task_id,
        "node": node,
        "mode": mode,
        "repo": norm_repo,
        "owner_repo": owner_repo,
        "base": base,
        "branch": branch,
        "agent": agent,
        "task": task_text,
    }

    if is_local_node(node):
        _dispatch_payload(cfg, payload)
    else:
        r = run_remote_sb(node, ["_delegate", "dispatch"], input_text=json.dumps(payload, ensure_ascii=False))
        if r.returncode != 0:
            detail = (r.stderr or r.stdout).strip() or f"退出码 {r.returncode}"
            raise SbError(f"向节点 {node} 派发任务失败: {detail}")

    if wait_flag:
        return _do_wait(cfg, node, task_id, timeout_s=timeout_s, interval_s=interval_s, as_json=as_json)

    if as_json:
        print(
            json.dumps(
                {
                    "id": task_id,
                    "node": node,
                    "mode": mode,
                    "repo": norm_repo,
                    "base": base,
                    "branch": branch,
                    "agent": agent,
                    "status": "queued",
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print(
            f"[sb] 已派发到 {node} (mode={mode}, repo={owner_repo or norm_repo}, branch={branch}); "
            f"查看: sb delegate log {task_id} --node {node} | 等待: sb delegate wait {task_id} --node {node}",
            file=sys.stderr,
        )
        print(task_id)
    return 0


def _cmd_ls(cfg: Config, args: list[str]) -> int:
    node = cfg.delegate_default_node
    as_json = False
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--node":
            node, i = _take_opt_value(args, i, a)
        elif a == "--json":
            as_json = True
            i += 1
        else:
            raise SbError(f"未知参数: {a}")

    tasks = _list_local_tasks(cfg) if is_local_node(node) else _fetch_remote_json(node, ["_delegate", "ls"])
    if as_json:
        print(json.dumps(tasks, ensure_ascii=False, indent=2))
        return 0

    rows: list[list[str]] = []
    for t in tasks:
        mode = str(t.get("mode") or "-")
        status = str(t.get("status") or "-")
        reason = str(t.get("reason") or "-")
        branch = str(t.get("branch") or "-")
        if mode == "pr":
            result = str(t.get("pr_url") or "-")
        else:
            result = "report" if status == "completed" else "-"
        rows.append([str(t.get("id") or "-"), mode, status, reason, branch, result])
    print(_format_table(["ID", "MODE", "STATUS", "REASON", "BRANCH", "RESULT"], rows))
    return 0


def _cmd_log(cfg: Config, args: list[str]) -> int:
    node = cfg.delegate_default_node
    as_json = False
    positionals: list[str] = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--node":
            node, i = _take_opt_value(args, i, a)
        elif a == "--json":
            as_json = True
            i += 1
        elif a.startswith("-"):
            raise SbError(f"未知参数: {a}")
        else:
            positionals.append(a)
            i += 1
    if len(positionals) != 1:
        raise SbError("sb delegate log 需要提供单个任务 ID")
    task_id = validate_task_id(positionals[0])

    data = _read_local_log(cfg, task_id) if is_local_node(node) else _fetch_remote_json(node, ["_delegate", "log", task_id])
    if as_json:
        print(json.dumps(data, ensure_ascii=False, indent=2))
        return 0

    meta = data["meta"]
    for key in ("id", "node", "mode", "repo", "base", "branch", "agent", "status", "reason", "agent_rc", "pr_url", "created_at", "started_at", "finished_at"):
        val = meta.get(key)
        if val is not None:
            print(f"{key}: {val}")
    print("\n== output ==")
    output = data.get("output") or ""
    if output:
        print(output.rstrip())
    print("\n== log ==")
    log_text = data.get("log") or ""
    if log_text:
        print(log_text.rstrip())
    return 0


def _cmd_wait(cfg: Config, args: list[str]) -> int:
    node = cfg.delegate_default_node
    timeout_s = 1800.0
    interval_s = 3.0
    as_json = False
    positionals: list[str] = []
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--node":
            node, i = _take_opt_value(args, i, a)
        elif a == "--timeout":
            raw, i = _take_opt_value(args, i, a)
            timeout_s = _parse_positive_float(raw, a)
        elif a == "--interval":
            raw, i = _take_opt_value(args, i, a)
            interval_s = _parse_positive_float(raw, a)
        elif a == "--json":
            as_json = True
            i += 1
        elif a.startswith("-"):
            raise SbError(f"未知参数: {a}")
        else:
            positionals.append(a)
            i += 1
    if len(positionals) != 1:
        raise SbError("sb delegate wait 需要提供单个任务 ID")
    task_id = validate_task_id(positionals[0])
    return _do_wait(cfg, node, task_id, timeout_s=timeout_s, interval_s=interval_s, as_json=as_json)


def cmd_delegate(cfg: Config, msb: Msb, args: list[str]) -> int:
    if not args or args[0] in ("-h", "--help", "help"):
        print(DELEGATE_USAGE)
        return 0
    sub, rest = args[0], args[1:]
    handlers: dict[str, Callable[[Config, list[str]], int]] = {
        "run": _cmd_run,
        "ls": _cmd_ls,
        "log": _cmd_log,
        "wait": _cmd_wait,
    }
    handler = handlers.get(sub)
    if handler is None:
        raise SbError(f"未知 delegate 子命令: {sub}\n{DELEGATE_USAGE}")
    return handler(cfg, rest)


def cmd_internal(cfg: Config, msb: Msb, args: list[str]) -> int:
    if not args:
        raise SbError("缺少内部子命令")
    sub, rest = args[0], args[1:]
    if sub == "dispatch":
        try:
            payload = json.loads(sys.stdin.read())
        except json.JSONDecodeError as e:
            raise SbError(f"dispatch 参数不是合法 JSON: {e}") from None
        meta = _dispatch_payload(cfg, payload)
        print(json.dumps(meta, ensure_ascii=False))
        return 0
    if sub == "worker":
        if len(rest) != 1:
            raise SbError("_delegate worker 需要任务 ID")
        return _run_worker(cfg, msb, validate_task_id(rest[0]))
    if sub == "ls":
        print(json.dumps(_list_local_tasks(cfg), ensure_ascii=False))
        return 0
    if sub == "log":
        if len(rest) != 1:
            raise SbError("_delegate log 需要任务 ID")
        print(json.dumps(_read_local_log(cfg, validate_task_id(rest[0])), ensure_ascii=False))
        return 0
    if sub == "wait":
        if not rest:
            raise SbError("_delegate wait 需要任务 ID")
        task_id = validate_task_id(rest[0])
        timeout_s = 1800.0
        interval_s = 3.0
        i = 1
        while i < len(rest):
            a = rest[i]
            if a == "--timeout":
                raw, i = _take_opt_value(rest, i, a)
                timeout_s = _parse_positive_float(raw, a)
            elif a == "--interval":
                raw, i = _take_opt_value(rest, i, a)
                interval_s = _parse_positive_float(raw, a)
            else:
                raise SbError(f"未知参数: {a}")
        print(json.dumps(_wait_local_task(cfg, task_id, timeout_s, interval_s), ensure_ascii=False))
        return 0
    raise SbError(f"未知内部子命令: _delegate {sub}")
