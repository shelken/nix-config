import argparse
from collections import defaultdict
import glob
import gzip
import json
import os
import sys


DEFAULT_LOG = "@trafficLogPath@"


def open_log(path):
    if path.endswith(".gz"):
        return gzip.open(path, "rt", encoding="utf-8", errors="replace")
    return open(path, "rt", encoding="utf-8", errors="replace")


def fmt_bytes(size):
    for unit in ("B", "KB", "MB", "GB"):
        if size < 1024 or unit == "GB":
            if unit == "B":
                return f"{size} B"
            return f"{size:.1f} {unit}"
        size /= 1024.0
    return f"{size:.1f} GB"


def collect_paths(log_path, include_all):
    if not include_all:
        return [log_path] if os.path.exists(log_path) else []
    base_dir = os.path.dirname(log_path) or "."
    prefix = os.path.splitext(os.path.basename(log_path))[0]
    pattern = os.path.join(base_dir, f"{prefix}*")
    return sorted(p for p in glob.glob(pattern) if os.path.isfile(p))


def summarize(paths):
    sessions = defaultdict(list)
    for path in paths:
        with open_log(path) as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue
                sid = entry.get("sid")
                if sid:
                    sessions[sid].append(entry)

    totals = defaultdict(lambda: [0, 0, 0])
    for entries in sessions.values():
        direct = [
            e for e in entries
            if e.get("host")
            and (e.get("outputBytes") is not None
                 or e.get("inputBytes") is not None)
        ]
        if direct:
            for e in direct:
                stat = totals[e["host"]]
                stat[0] += 1
                stat[1] += int(e.get("outputBytes") or 0)
                stat[2] += int(e.get("inputBytes") or 0)
            continue

        host = next((e["host"] for e in entries if e.get("host")), None)
        if not host:
            continue
        stat = totals[host]
        stat[0] += 1
        stat[1] += sum(int(e.get("outputBytes") or 0) for e in entries)
        stat[2] += sum(int(e.get("inputBytes") or 0) for e in entries)

    return sorted(totals.items(), key=lambda kv: kv[1][1], reverse=True)


def main():
    parser = argparse.ArgumentParser(
        description="Summarize github-runner outbound traffic logs."
    )
    parser.add_argument(
        "--log", default=DEFAULT_LOG, help="Path to gost traffic JSONL log"
    )
    parser.add_argument(
        "-a", "--all", action="store_true", help="Include rotated .gz logs"
    )
    parser.add_argument(
        "-n", "--top", type=int, default=15, help="Max hosts to display"
    )
    args = parser.parse_args()

    try:
        paths = collect_paths(args.log, args.all)
    except OSError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if not paths:
        print(f"no traffic log found at {args.log}", file=sys.stderr)
        return 1

    try:
        rows = summarize(paths)
    except PermissionError as exc:
        print(
            f"permission denied reading {exc.filename} (try sudo)",
            file=sys.stderr,
        )
        return 1

    if not rows:
        print("no recorded traffic")
        return 0

    print(f"{'HOST':<42} {'CONN':>6} {'DOWN':>10} {'UP':>10}")
    for host, (count, down, up) in rows[: args.top]:
        print(
            f"{host:<42} {count:>6} {fmt_bytes(down):>10} {fmt_bytes(up):>10}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
