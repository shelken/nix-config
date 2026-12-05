import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ACTION_LATEST = re.compile(r"^\s*(?:-\s*)?uses:\s*\S+@latest\b")
MISE_LATEST = re.compile(r"""=\s*["']latest["']""")


def tracked(pattern: str) -> list[str]:
    return [
        p.removeprefix("./")
        for p in subprocess.run(
            ["git", "ls-files", "-z", "--", pattern],
            cwd=ROOT, capture_output=True, text=True, check=True,
        ).stdout.split("\0")
        if p
    ]


def main() -> int:
    errors: list[str] = []

    for rel in tracked(".github/workflows/*.yml") + tracked(".github/workflows/*.yaml"):
        for i, line in enumerate((ROOT / rel).read_text(encoding="utf-8").split("\n"), 1):
            if ACTION_LATEST.match(line):
                errors.append(f"{rel}:{i}  Action 用了 @latest，改用固定 tag 或 commit sha")

    for rel in tracked("*mise.toml") + tracked("*mise.*.toml") + tracked(".mise.toml"):
        for i, line in enumerate((ROOT / rel).read_text(encoding="utf-8").split("\n"), 1):
            if MISE_LATEST.search(line):
                errors.append(f"{rel}:{i}  mise 工具用 latest，改用具体版本号")

    for e in errors:
        print(e, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
