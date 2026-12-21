#!/usr/bin/env python3
"""对比 base / head 的 firmware.lock.json，把变化渲染并幂等同步为一条 PR 评论。"""
import argparse
import json
import os
import re
import sys
import urllib.request

MARKER = "<!-- renovate-firmware-diff -->"
COMMENT_LIMIT = 60000
SHA_RE = re.compile(r"~([0-9a-f]{7,40})(?:$|-)")
DRY_RUN = False


def read_json(path: str) -> dict:
    with open(path, encoding="utf-8") as file:
        return json.load(file)


def log(message: str) -> None:
    print(message, file=sys.stderr)


def github_json(method: str, url: str, token: str, payload: dict | None = None) -> dict | list:
    log(f"{method} {url}" + (" (dry-run，只打印)" if DRY_RUN and method != "GET" else ""))
    if DRY_RUN and method != "GET":
        return {}
    data = None if payload is None else json.dumps(payload).encode()
    headers = {"Accept": "application/vnd.github+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if data is not None:
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def extract_sha(version: str | None) -> str | None:
    if not version:
        return None
    match = SHA_RE.search(version)
    return match.group(1) if match else None


def branch_of(lock: dict) -> str:
    version = lock.get("request", {}).get("version", "")
    parts = version.split(".")
    if len(parts) >= 2:
        return f"openwrt-{parts[0]}.{parts[1]}"
    return "master"


def change_link(pkg: str, old: str | None, new: str | None, branch: str) -> str:
    if old is None:
        return "新增"
    if new is None:
        return "移除"
    old_sha = extract_sha(old)
    new_sha = extract_sha(new)
    if pkg.startswith("luci-") and old_sha and new_sha and old_sha != new_sha:
        return f"[compare](https://github.com/immortalwrt/luci/compare/{old_sha}...{new_sha})"
    if pkg == "luci-theme-argon":
        return f"[commits](https://github.com/immortalwrt/luci/commits/{branch}/themes/luci-theme-argon)"
    if pkg == "bird2c":
        return "[BIRD upstream](https://gitlab.nic.cz/labs/bird/-/tags)"
    if pkg == "avahi-nodbus-daemon":
        return "[avahi upstream](https://github.com/avahi/avahi/tags)"
    if pkg == "prometheus-node-exporter-lua":
        return f"[commits](https://github.com/immortalwrt/packages/commits/{branch}/utils/prometheus-node-exporter-lua)"
    if pkg.startswith("luci-"):
        return f"[commits](https://github.com/immortalwrt/luci/commits/{branch})"
    return "-"


def render_body(base_lock: dict, head_lock: dict) -> str:
    base_manifest = base_lock.get("manifest", {})
    head_manifest = head_lock.get("manifest", {})
    explicit = set(base_lock.get("request", {}).get("packages", [])) | set(
        head_lock.get("request", {}).get("packages", [])
    )
    changed = sorted(
        pkg
        for pkg in base_manifest.keys() | head_manifest.keys()
        if base_manifest.get(pkg) != head_manifest.get(pkg)
    )
    explicit_changed = [pkg for pkg in changed if pkg in explicit]
    other_changed = [pkg for pkg in changed if pkg not in explicit]
    version_code = head_lock.get("version_code", "unknown")
    branch = branch_of(head_lock)

    lines = [
        MARKER,
        "### router-mine 固件锁文件已同步",
        "",
        f"`firmware.lock.json` 已通过 ASU 重建（`{version_code}`）。",
        "",
        f"#### 显式声明的包变化（{len(explicit_changed)}）",
        "",
    ]
    if explicit_changed:
        lines.extend(
            [
                "| 软件包 | 原版本 | 新版本 | 变更链接 |",
                "| :-- | :-- | :-- | :-- |",
            ]
        )
        for pkg in explicit_changed:
            old = base_manifest.get(pkg)
            new = head_manifest.get(pkg)
            link = change_link(pkg, old, new, branch)
            lines.append(f"| `{pkg}` | `{old or '-'}` | `{new or '-'}` | {link} |")
    else:
        lines.append("显式声明的包版本未变化。")

    if other_changed:
        lines.extend(
            [
                "",
                f"<details><summary>其余随源更新/增删的包（{len(other_changed)}）</summary>",
                "",
                "| 软件包 | 原版本 | 新版本 |",
                "| :-- | :-- | :-- |",
            ]
        )
        for pkg in other_changed:
            lines.append(
                f"| `{pkg}` | `{base_manifest.get(pkg, '-')}` | `{head_manifest.get(pkg, '-')}` |"
            )
        lines.extend(["", "</details>"])

    footer = [
        "",
        "<sub>合并前可手动触发 `Security Scan` 核对安全公告；合并后本机运行 `just router::firmware-build` → `just router::acceptance` → `just router::upgrade` 刷机。</sub>",
    ]
    body = "\n".join(lines + footer)
    if len(body) <= COMMENT_LIMIT:
        return body

    if other_changed:
        details_header = f"<details><summary>其余随源更新/增删的包（{len(other_changed)}）</summary>"
        trimmed_lines = lines[: lines.index(details_header)]
        trimmed_lines.append(
            f"其余随源更新/增删的包共 {len(other_changed)} 个，超过评论长度上限，请直接查看 PR diff。"
        )
        return "\n".join(trimmed_lines + footer)
    return body[: COMMENT_LIMIT - 20] + "\n…（已截断）"


def sync_comment(repository_name: str, pull_request: str, body: str, token: str) -> None:
    page = 1
    while True:
        comments = github_json(
            "GET",
            f"https://api.github.com/repos/{repository_name}/issues/{pull_request}/comments?per_page=100&page={page}",
            token,
        )
        if not isinstance(comments, list):
            raise TypeError("GitHub comments response must be an array")
        for comment in comments:
            if comment["user"]["login"] == "github-actions[bot]" and MARKER in comment["body"]:
                github_json(
                    "PATCH",
                    f"https://api.github.com/repos/{repository_name}/issues/comments/{comment['id']}",
                    token,
                    {"body": body},
                )
                return
        if len(comments) < 100:
            break
        page += 1
    github_json(
        "POST",
        f"https://api.github.com/repos/{repository_name}/issues/{pull_request}/comments",
        token,
        {"body": body},
    )


def main() -> None:
    global DRY_RUN
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-lock")
    parser.add_argument("--head-lock")
    parser.add_argument("--pull-request")
    parser.add_argument("--message")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--print-body", action="store_true")
    args = parser.parse_args()
    DRY_RUN = args.dry_run
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""

    if args.message:
        body = f"{MARKER}\n{args.message}"
    elif args.base_lock and args.head_lock:
        body = render_body(read_json(args.base_lock), read_json(args.head_lock))
    else:
        parser.error("需要传 --message 或同时传 --base-lock 与 --head-lock")
    if args.print_body:
        print(body)
    if args.pull_request:
        sync_comment(os.environ["GITHUB_REPOSITORY"], args.pull_request, body, token)


if __name__ == "__main__":
    main()
