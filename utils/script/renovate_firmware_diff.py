#!/usr/bin/env python3
"""对比 base / head 的 firmware.lock.json，向 stdout 输出 PR 评论 Markdown。"""
import json
import re
import sys

MARKER = "<!-- renovate-firmware-diff -->"
SHA_RE = re.compile(r"~([0-9a-f]{7,40})(?:$|-)")
IMMORTALWRT_LUCI = "https://github.com/immortalwrt/luci"
UPSTREAM_LINKS = {
    "luci-theme-argon": f"[commits]({IMMORTALWRT_LUCI}/commits/{{branch}}/themes/luci-theme-argon)",
    "bird2c": "[BIRD upstream](https://gitlab.nic.cz/labs/bird/-/tags)",
    "avahi-nodbus-daemon": "[avahi upstream](https://github.com/avahi/avahi/tags)",
    "prometheus-node-exporter-lua": "[commits](https://github.com/immortalwrt/packages/commits/{branch}/utils/prometheus-node-exporter-lua)",
}


def markdown_table(headers: list[str], rows: list[list[str]]) -> str:
    return "\n".join(f"| {' | '.join(row)} |" for row in [headers, [":--"] * len(headers), *rows])


def change_link(pkg: str, old: str | None, new: str | None, branch: str) -> str:
    if old is None:
        return "新增"
    if new is None:
        return "移除"
    is_luci = pkg.startswith("luci-")
    old_sha, new_sha = SHA_RE.search(old), SHA_RE.search(new)
    if is_luci and old_sha and new_sha and old_sha.group(1) != new_sha.group(1):
        return f"[compare]({IMMORTALWRT_LUCI}/compare/{old_sha.group(1)}...{new_sha.group(1)})"
    default = f"[commits]({IMMORTALWRT_LUCI}/commits/{{branch}})" if is_luci else "-"
    return UPSTREAM_LINKS.get(pkg, default).format(branch=branch)


def render(base: dict, head: dict) -> str:
    base_m, head_m = base["manifest"], head["manifest"]
    explicit = set(base["request"]["packages"]) | set(head["request"]["packages"])
    branch = "openwrt-" + ".".join(head["request"]["version"].split(".")[:2])

    explicit_rows, other_rows = [], []
    for pkg in sorted(base_m.keys() | head_m.keys()):
        old, new = base_m.get(pkg), head_m.get(pkg)
        if old == new:
            continue
        row = [f"`{pkg}`", f"`{old or '-'}`", f"`{new or '-'}`"]
        if pkg in explicit:
            explicit_rows.append([*row, change_link(pkg, old, new, branch)])
        else:
            other_rows.append(row)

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
    return "\n\n".join(sections)


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8") as base_f, open(sys.argv[2], encoding="utf-8") as head_f:
        print(render(json.load(base_f), json.load(head_f)))
