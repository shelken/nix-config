import argparse
import re
import sys
from pathlib import Path

TYPES = {"feat", "fix", "docs", "style", "refactor", "perf", "test", "build", "ci", "chore", "revert"}
PATTERN = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[^)]+)\))?: (?P<subject>.+)$")


def main() -> int:
    p = argparse.ArgumentParser(description="提交消息格式检查（Conventional Commits）")
    p.add_argument("msg_file", help="pre-commit 传入的提交消息文件")
    args = p.parse_args()

    title = Path(args.msg_file).read_text(encoding="utf-8").split("\n", 1)[0].strip()
    if title.startswith("Merge") or title.startswith("Revert"):
        return 0

    m = PATTERN.match(title)
    if not m:
        print(f"ERROR: 提交标题不符合 Conventional Commits 格式：{title}", file=sys.stderr)
        print("  格式：type(scope): 英文标题，type 取 " + ", ".join(sorted(TYPES)), file=sys.stderr)
        return 1
    if m.group("type") not in TYPES:
        print(f"ERROR: 提交类型 {m.group('type')} 不在允许集合：{sorted(TYPES)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
