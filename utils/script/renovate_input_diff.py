#!/usr/bin/env python3
"""对比 base / head 的 flake.lock，输出变化 input 与启用 skill 目录的 Markdown 报告。"""
import argparse
import html
import json
import os
import re
import sys
import urllib.parse
import urllib.request

COMPARE_FILE_LIMIT = 300
COMMENT_BYTE_LIMIT = 58_000
TITLE = "## 📦 flake.lock 变更"


def read_json(path: str) -> dict:
    with open(path, encoding="utf-8") as file:
        return json.load(file)


def github_get(url: str, token: str) -> dict:
    headers = {"Accept": "application/vnd.github+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=30) as response:
        data = json.load(response)
    if not isinstance(data, dict):
        raise TypeError("GitHub compare response must be an object")
    return data


def inputs_of(lock: dict) -> dict:
    nodes = lock.get("nodes", {})
    result = {}
    for name, ref in (nodes.get("root", {}).get("inputs") or {}).items():
        node_name = ref[0] if isinstance(ref, list) and ref else ref
        node = nodes.get(node_name) if isinstance(node_name, str) else None
        if node is not None:
            result[name] = node
    return result


def rev_of(node: dict | None) -> str | None:
    return (node or {}).get("locked", {}).get("rev")


def source_of(node: dict | None) -> str | None:
    node = node or {}
    for attrs in (node.get("locked") or {}, node.get("original") or {}):
        owner, repo = attrs.get("owner"), attrs.get("repo")
        if owner and repo:
            return f"{owner}/{repo}"
    url = (node.get("locked") or {}).get("url") or (node.get("original") or {}).get("url") or ""
    if "://" not in url:
        return None
    parts = [part for part in urllib.parse.urlparse(url).path.strip("/").split("/") if part]
    if len(parts) < 2:
        return None
    return f"{parts[0]}/{parts[1].removesuffix('.git')}"


def changed_inputs(base_lock: dict, head_lock: dict) -> list[tuple[str, dict | None, dict | None]]:
    before, after = inputs_of(base_lock), inputs_of(head_lock)
    return [
        (name, before.get(name), after.get(name))
        for name in sorted(set(before) | set(after))
        if before.get(name) is None or after.get(name) is None or before[name] != after[name]
    ]


def short(rev: str | None) -> str:
    return rev[:7] if rev else "?"


def matches_dirs(file: dict, dirs: list[str]) -> bool:
    paths = [file["filename"]]
    if file.get("previous_filename"):
        paths.append(file["previous_filename"])
    return any(
        path == directory or path.startswith(f"{directory}/")
        for path in paths
        for directory in dirs
    )


def render_file(file: dict) -> str:
    summary = (
        f"<b><code>{html.escape(file['filename'], quote=True)}</code></b> "
        f"({html.escape(file['status'])}, +{file['additions']}, -{file['deletions']})"
    )
    patch = file.get("patch")
    if patch is None:
        return f"<details><summary>{summary}</summary>\n\n_diff 过大，GitHub 未返回内容：[查看文件]({file['blob_url']})_\n\n</details>"
    longest = max((len(run) for run in re.findall(r"`+", patch)), default=0)
    fence = "`" * max(3, longest + 1)
    return f"<details><summary>{summary}</summary>\n\n{fence}diff\n{patch.rstrip()}\n{fence}\n\n</details>"


def input_blocks(
    name: str, before: dict | None, after: dict | None, dirs: list[str], token: str
) -> list[str]:
    before_rev, after_rev = rev_of(before), rev_of(after)
    repo = source_of(after or before)
    lines = [f"### `{name}`"]
    if before is None:
        lines.append(f"新增 input，锁定 `{short(after_rev)}`")
    elif after is None:
        lines.append(f"移除 input，原锁定 `{short(before_rev)}`")
    elif before_rev == after_rev:
        lines.append(f"input 定义变了，rev 未变（`{short(after_rev)}`）")
    else:
        lines.append(f"`{short(before_rev)}` → `{short(after_rev)}`")
    if repo and before_rev and after_rev and before_rev != after_rev:
        lines.append(f"🔗 [完整对比](https://github.com/{repo}/compare/{before_rev}...{after_rev})")
    blocks = ["\n".join(lines)]
    if not dirs or not repo or not before_rev or not after_rev or before_rev == after_rev:
        return blocks
    all_files = github_get(
        f"https://api.github.com/repos/{repo}/compare/{before_rev}...{after_rev}", token
    ).get("files", [])
    files = [file for file in all_files if matches_dirs(file, dirs)]
    incomplete = len(all_files) >= COMPARE_FILE_LIMIT
    if not files:
        if incomplete:
            blocks.append(
                "_GitHub compare 只返回前 300 个文件，结果不完整：已启用目录内是否有改动请在完整对比里确认。_"
            )
        else:
            blocks.append(f"_已启用的 skill 目录（{len(dirs)} 个）内没有文件改动。_")
        return blocks
    blocks.append(f"#### 已启用目录内的改动：{len(files)} 个文件")
    blocks.extend(render_file(file) for file in files)
    if incomplete:
        blocks.append("_GitHub compare 最多返回 300 个文件，已启用目录的改动可能不完整，见上方完整对比。_")
    return blocks


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-lock", required=True)
    parser.add_argument("--head-lock", required=True)
    parser.add_argument("--base-skill-dirs", required=True)
    parser.add_argument("--head-skill-dirs", required=True)
    parser.add_argument("--output")
    parser.add_argument("--summary")
    parser.add_argument("--run-url", default="")
    args = parser.parse_args()
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""

    base_dirs = read_json(args.base_skill_dirs)
    head_dirs = read_json(args.head_skill_dirs)
    changed = changed_inputs(read_json(args.base_lock), read_json(args.head_lock))
    if not changed:
        print("flake.lock 里没有 input 变化，跳过输出", file=sys.stderr)
        return
    blocks = [TITLE]
    for name, before, after in changed:
        dirs = sorted({*base_dirs.get(name, []), *head_dirs.get(name, [])})
        blocks.extend(input_blocks(name, before, after, dirs, token))
    rendered = "\n\n".join(blocks) + "\n"
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as file:
            file.write(rendered)
    comment_body = rendered
    if len(rendered.encode("utf-8")) > COMMENT_BYTE_LIMIT:
        comment_body = f"{TITLE}\n\n> [!WARNING]\n> 完整 diff 超过评论上限，请查看 [Job Summary]({args.run_url})。\n"
    if args.output:
        with open(args.output, "w", encoding="utf-8") as file:
            file.write(comment_body)
    else:
        print(comment_body, end="")


if __name__ == "__main__":
    main()
