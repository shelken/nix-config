import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASELINE = Path(__file__).resolve().with_name("docs-lint-baseline.json")

CURLY_QUOTES = ("“", "”")
DASHES = ("—", "–")
SKIP_DIRS = ("/references/", "/examples/", "/templates/")
SKIP_SKILLS = ("/ste/", "/waza-write/")
ROOT_DOCS = {"README.md", "GLOSSARY.md", "CODING_STANDARDS.md"}


def has_cjk(line: str) -> bool:
    return any("一" <= ch <= "鿿" for ch in line)


def in_scope(rel: str) -> bool:
    if rel.startswith("docs/"):
        return True
    if rel in ROOT_DOCS:
        return True
    if rel.endswith("SKILL.md"):
        padded = "/" + rel
        if any(d in padded for d in SKIP_DIRS):
            return False
        if any(s in padded for s in SKIP_SKILLS):
            return False
        return True
    return False


def scan_text(text: str) -> list[tuple[int, str]]:
    issues: list[tuple[int, str]] = []
    lines = text.split("\n")
    in_code = False
    in_front = bool(lines) and lines[0].strip() == "---"

    for i, line in enumerate(lines, 1):
        if in_front:
            if line.strip() == "---":
                in_front = False
            continue
        if re.match(r"^\s*```", line):
            in_code = not in_code
            continue
        if in_code:
            continue
        stripped = line.lstrip()
        if stripped.startswith("|") or stripped.startswith("<"):
            continue
        if not has_cjk(line):
            continue
        for ch in CURLY_QUOTES:
            if ch in line:
                issues.append((i, f"弯引号 {ch}，中文引号用『』或「」"))
        for ch in DASHES:
            if ch in line:
                issues.append((i, f"破折号 {ch}，改用逗号、句号或冒号"))
    return issues


def scan() -> dict[str, list[tuple[int, str]]]:
    tracked = subprocess.run(
        ["git", "ls-files", "-z", "--", "*.md"],
        cwd=ROOT, capture_output=True, text=True, check=True,
    ).stdout.split("\0")
    out: dict[str, list[tuple[int, str]]] = {}
    for rel in tracked:
        rel = rel.removeprefix("./")
        if not rel.endswith(".md") or not in_scope(rel):
            continue
        text = (ROOT / rel).read_text(encoding="utf-8", errors="replace")
        issues = scan_text(text)
        if issues:
            out[rel] = issues
    return out


def write_baseline(counts: dict[str, int], old_total: int) -> None:
    nonzero = {rel: val for rel, val in sorted(counts.items()) if val > 0}
    BASELINE.write_text(json.dumps(nonzero, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"Updated {BASELINE.name}: {old_total} -> {sum(nonzero.values())} issues "
          f"({len(nonzero)} files)")


def main() -> int:
    p = argparse.ArgumentParser(description="文档标点 lint（棘轮）")
    p.add_argument("--check", action="store_true", help="只读校验，超基线即失败")
    p.add_argument("--tighten", action="store_true", help="超基线失败，减少时自动收紧")
    p.add_argument("--dump", action="store_true", help="打印所有问题")
    args = p.parse_args()

    scanned = scan()
    if args.dump:
        total = files = 0
        for rel, issues in scanned.items():
            files += 1
            total += len(issues)
            for line, msg in issues:
                print(f"{rel}:{line}  {msg}")
        print(f"summary: {total} issues across {files} files")
        return 0

    had_base = BASELINE.exists() and BASELINE.stat().st_size > 0
    old = json.loads(BASELINE.read_text(encoding="utf-8")) if had_base else {}
    cur = {rel: len(issues) for rel, issues in scanned.items()}

    if not had_base:
        if args.tighten:
            write_baseline(cur, 0)
            return 0
        print(f"ERROR: 缺少基线 {BASELINE}，先运行 --tighten 建立", file=sys.stderr)
        return 1

    errors: list[str] = []
    stale: list[str] = []
    for rel in sorted({*old, *cur}):
        allowed = old.get(rel, 0)
        actual = cur.get(rel, 0)
        if actual > allowed:
            lines = [f"  L{line}: {msg}" for line, msg in scanned[rel]]
            errors.append(f"{rel}: {actual} 处超过基线 {allowed}\n" + "\n".join(lines))
        elif actual < allowed:
            stale.append(f"{rel}: {allowed} -> {actual}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    if stale:
        if args.tighten:
            write_baseline(cur, sum(old.values()))
            return 0
        print(
            f"ERROR: {len(stale)} 个文件问题已减少但基线未收紧，"
            "运行 python3 lint/docs-lint.py --tighten：\n  " + "\n  ".join(stale[:10]),
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
