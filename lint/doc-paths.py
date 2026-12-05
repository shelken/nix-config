import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RULES = {
    "docs/user-guide": (re.compile(r"^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*\.md$"), "NN-<slug>.md"),
    "postmortems": (re.compile(r"^\d{3}-[a-z0-9]+(?:-[a-z0-9]+)*\.md$"), "NNN-<slug>.md"),
}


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
    for d, (pattern, form) in RULES.items():
        for rel in tracked(f"{d}/*.md"):
            name = Path(rel).name
            if name == "README.md":
                continue
            if not pattern.match(name):
                errors.append(f"{rel}: 文件名应为 {form}")

    for e in errors:
        print(e, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
