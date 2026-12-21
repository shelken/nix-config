#!/usr/bin/env python3
"""对比 base / head 的 firmware.lock.json，向 stdout 输出 PR 评论 Markdown。"""
import json
import re
import sys

MARKER = "<!-- renovate-firmware-diff -->"
SHA_RE = re.compile(r"~([0-9a-f]{7,40})(?:$|-)")
LUCI_COMMITS = "[commits](https://github.com/immortalwrt/luci/commits/{branch})"
UPSTREAM_LINKS = {
    "luci-theme-argon": "[commits](https://github.com/immortalwrt/luci/commits/{branch}/themes/luci-theme-argon)",
    "bird2c": "[BIRD upstream](https://gitlab.nic.cz/labs/bird/-/tags)",
    "avahi-nodbus-daemon": "[avahi upstream](https://github.com/avahi/avahi/tags)",
    "prometheus-node-exporter-lua": "[commits](https://github.com/immortalwrt/packages/commits/{branch}/utils/prometheus-node-exporter-lua)",
}


def markdown_table(headers: list[str], rows: list[list[str]]) -> str:
    divider = [" :-- "] * len(headers)
    body = ["| " + " | ".join(row) + " |" for row in rows]
    return "\n".join(["| " + " | ".join(headers) + " |", "|" + "|".join(divider) + "|", *body])


def change_link(pkg: str, old: str | None, new: str | None, branch: str) -> str:
    if old is None:
        return "新增"
    if new is None:
        return "移除"
    old_sha, new_sha = SHA_RE.search(old), SHA_RE.search(new)
    is_luci = pkg.startswith("luci-")
    if is_luci and old_sha and new_sha and old_sha.group(1) != new_sha.group(1):
        return f"[compare](https://github.com/immortalwrt/luci/compare/{old_sha.group(1)}...{new_sha.group(1)})"
    default = LUCI_COMMITS if is_luci else "-"
    return UPSTREAM_LINKS.get(pkg, default).format(branch=branch)


def render(base: dict, head: dict) -> str:
    base_m, head_m = base["manifest"], head["manifest"]
    explicit = set(base["request"]["packages"]) | set(head["request"]["packages"])
    changed = sorted(k for k in base_m.keys() | head_m.keys() if base_m.get(k) != head_m.get(k))
    branch = "openwrt-" + ".".join(head["request"]["version"].split(".")[:2])

    explicit_rows = [
        [
            f"`{pkg}`",
            f"`{base_m.get(pkg, '-')}`",
            f"`{head_m.get(pkg, '-')}`",
            change_link(pkg, base_m.get(pkg), head_m.get(pkg), branch),
        ]
        for pkg in changed
        if pkg in explicit
    ]
    other_rows = [
        [f"`{pkg}`", f"`{base_m.get(pkg, '-')}`", f"`{head_m.get(pkg, '-')}`"]
        for pkg in changed
        if pkg not in explicit
    ]

    sections = [
        MARKER,
        "### router-mine 固件锁文件已同步",
        f"`firmware.lock.json` 已通过 ASU 重建（`{head['version_code']}`）。",
        f"#### 显式声明的包变化（{len(explicit_rows)}）",
        markdown_table(["软件包", "原版本", "新版本", "变更链接"], explicit_rows)
        if explicit_rows
        else "显式声明的包版本未变化。",
    ]
    if other_rows:
        sections.append(
            f"<details><summary>其余随源更新/增删的包（{len(other_rows)}）</summary>\n\n"
            + markdown_table(["软件包", "原版本", "新版本"], other_rows)
            + "\n\n</details>"
        )
    sections.append(
        "<sub>合并前可手动触发 `Security Scan` 核对安全公告；合并后本机运行 `just router::firmware-build` → `just router::acceptance` → `just router::upgrade` 刷机。</sub>"
    )
    return "\n\n".join(sections)


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as base_f, open(sys.argv[2], encoding="utf-8") as head_f:
        print(render(json.load(base_f), json.load(head_f)))
