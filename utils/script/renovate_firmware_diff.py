#!/usr/bin/env python3
"""对比 base / head 的 firmware.lock.json，向 stdout 输出 PR 评论 Markdown。"""
import json
import re
import sys

MARKER = "<!-- renovate-firmware-diff -->"
SHA_RE = re.compile(r"~([0-9a-f]{7,40})(?:$|-)")


def extract_sha(version: str | None) -> str | None:
    match = SHA_RE.search(version or "")
    return match.group(1) if match else None


def branch_of(lock: dict) -> str:
    parts = lock.get("request", {}).get("version", "").split(".")
    return f"openwrt-{parts[0]}.{parts[1]}" if len(parts) >= 2 else "master"


def change_link(pkg: str, old: str | None, new: str | None, branch: str) -> str:
    if old is None:
        return "新增"
    if new is None:
        return "移除"
    old_sha, new_sha = extract_sha(old), extract_sha(new)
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


def render(base_lock: dict, head_lock: dict) -> str:
    base_m, head_m = base_lock.get("manifest", {}), head_lock.get("manifest", {})
    explicit = set(base_lock.get("request", {}).get("packages", [])) | set(
        head_lock.get("request", {}).get("packages", [])
    )
    changed = sorted(k for k in base_m.keys() | head_m.keys() if base_m.get(k) != head_m.get(k))
    explicit_changed = [k for k in changed if k in explicit]
    other_changed = [k for k in changed if k not in explicit]
    branch = branch_of(head_lock)

    lines = [
        MARKER,
        "### router-mine 固件锁文件已同步",
        "",
        f"`firmware.lock.json` 已通过 ASU 重建（`{head_lock.get('version_code', 'unknown')}`）。",
        "",
        f"#### 显式声明的包变化（{len(explicit_changed)}）",
        "",
    ]
    if explicit_changed:
        lines += ["| 软件包 | 原版本 | 新版本 | 变更链接 |", "| :-- | :-- | :-- | :-- |"]
        for pkg in explicit_changed:
            old, new = base_m.get(pkg), head_m.get(pkg)
            lines.append(f"| `{pkg}` | `{old or '-'}` | `{new or '-'}` | {change_link(pkg, old, new, branch)} |")
    else:
        lines.append("显式声明的包版本未变化。")

    if other_changed:
        lines += [
            "",
            f"<details><summary>其余随源更新/增删的包（{len(other_changed)}）</summary>",
            "",
            "| 软件包 | 原版本 | 新版本 |",
            "| :-- | :-- | :-- |",
        ]
        lines += [f"| `{pkg}` | `{base_m.get(pkg, '-')}` | `{head_m.get(pkg, '-')}` |" for pkg in other_changed]
        lines += ["", "</details>"]

    lines += [
        "",
        "<sub>合并前可手动触发 `Security Scan` 核对安全公告；合并后本机运行 `just router::firmware-build` → `just router::acceptance` → `just router::upgrade` 刷机。</sub>",
    ]
    return "\n".join(lines)


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as base_f, open(sys.argv[2], encoding="utf-8") as head_f:
        print(render(json.load(base_f), json.load(head_f)))
