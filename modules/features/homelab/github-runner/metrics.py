import json
import os
import re
import socket
import subprocess
import sys
import time
from collections import defaultdict
from pathlib import Path

TOOLS = {
    "bun",
    "cargo",
    "curl",
    "gh",
    "git",
    "git-remote-http",
    "git-remote-https",
    "go",
    "mise",
    "node",
    "pip",
    "ruby",
    "swift",
    "swift-package",
    "swiftpm",
    "uv",
    "wget",
    "xcodebuild",
}
CACHES = ["bun", "cargo", "go-build", "go-mod", "mise", "swiftpm", "tools", "uv", "xdg", "xcode"]
ENDPOINT = str(Path(os.environ["RUNNER_TEMP"]) / "job-metrics.sock")


def sample(worker, peaks):
    rows = subprocess.check_output(
        ["/bin/ps", "-U", str(os.getuid()), "-o", "pid=,ppid="], timeout=2
    )
    children = defaultdict(list)
    for line in rows.splitlines():
        pid, parent = map(int, line.split())
        children[parent].append(pid)
    descendants = set()
    pending = children[worker]
    while pending:
        pid = pending.pop()
        descendants.add(pid)
        pending.extend(children[pid])

    rows = subprocess.check_output(
        ["/usr/bin/nettop", "-n", "-P", "-x", "-L", "1", "-J", "bytes_in,bytes_out"],
        text=True,
        errors="replace",
        timeout=2,
    )
    for line in rows.splitlines()[1:]:
        fields = line.rstrip(",").rsplit(",", 2)
        if len(fields) != 3:
            continue
        process, rx, tx = fields
        name, _, pid = process.rpartition(".")
        if not pid.isdigit() or int(pid) not in descendants or not rx.isdigit() or not tx.isdigit():
            continue
        key = (name if name in TOOLS else "other", pid)
        prev_rx, prev_tx = peaks.get(key, (0, 0))
        peaks[key] = max(prev_rx, int(rx)), max(prev_tx, int(tx))


def cache_size(path, deadline):
    remaining = deadline - time.monotonic()
    if remaining <= 0 or path.is_symlink():
        return None
    if not path.exists():
        return 0
    try:
        output = subprocess.check_output(
            ["/usr/bin/du", "-skx", path],
            timeout=min(0.25, remaining),
            stderr=subprocess.DEVNULL,
        )
        return int(output.split()[0]) * 1024
    except (OSError, subprocess.SubprocessError):
        return None


def cache_sizes(cache):
    deadline = time.monotonic() + 1
    return {name: cache_size(cache / name, deadline) for name in CACHES}


def cache_changes(before, after):
    changes = {}
    for name, start in before.items():
        end = after[name]
        if start == end == 0:
            continue
        delta = None if start is None or end is None else end - start
        changes[name] = {"before": start, "after": end, "delta": delta}
    return changes


def history(directory, job):
    cutoff = time.time() - 30 * 86400
    reports = []
    for path in directory.glob("*.json"):
        if not re.fullmatch(r"\d+-\d+-\d+\.json", path.name) or path.is_symlink():
            continue
        modified = path.stat().st_mtime
        if modified < cutoff:
            path.unlink()
        elif path.is_file():
            reports.append((modified, path))
    previous = []
    for _, path in sorted(reports, reverse=True):
        try:
            data = json.loads(path.read_text())
        except (OSError, ValueError):
            continue
        if data.get("job") == job:
            previous.append(data)
            if len(previous) == 2:
                break
    return previous


def repeated(values):
    large = sorted(value for value in values if value >= 10 * 1024**2)
    return any(high <= low * 1.1 for low, high in zip(large, large[2:]))


def summarize(peaks, previous):
    network = defaultdict(lambda: {"rx": 0, "tx": 0})
    downloads = defaultdict(list)
    for (name, _), (rx, tx) in peaks.items():
        network[name]["rx"] += rx
        network[name]["tx"] += tx
        downloads[name].append(rx)
    for name, totals in network.items():
        past = [p["network_bytes"].get(name, {}).get("rx", 0) for p in previous]
        if past:
            totals["rx_change"] = totals["rx"] - past[0]
        if name == "other":
            continue
        if repeated(downloads[name]):
            totals["similar_processes"] = True
        if repeated([totals["rx"], *past]):
            totals["similar_jobs"] = True
    return network


def save(directory, worker, started, peaks, samples, missed, before):
    if directory.is_symlink():
        raise ValueError("指标目录不能是符号链接")
    elapsed = round(time.monotonic() - started, 2)
    after = cache_sizes(directory.parent / "cache")
    previous = history(directory, os.environ["GITHUB_JOB"])
    report = {
        "run": int(os.environ["GITHUB_RUN_ID"]),
        "attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]),
        "job": os.environ["GITHUB_JOB"],
        "seconds": elapsed,
        "samples": samples,
        "missed_samples": missed,
        "network_bytes": summarize(peaks, previous),
        "cache_bytes": cache_changes(before, after),
    }
    if previous:
        report["previous_run"] = previous[0]["run"]
        report["seconds_change"] = round(elapsed - previous[0]["seconds"], 2)
    path = directory / f"{report['run']}-{report['attempt']}-{worker}.json"
    with path.open("x") as output:
        print(json.dumps(report), file=output)
    return any(
        tool.get("similar_jobs") or tool.get("similar_processes")
        for tool in report["network_bytes"].values()
    )


def monitor(listener, worker, directory, before):
    started = time.monotonic()
    peaks = {}
    samples = missed = 0
    listener.settimeout(2)
    client = None
    while True:
        os.kill(worker, 0)
        try:
            sample(worker, peaks)
            samples += 1
        except (subprocess.SubprocessError, OSError):
            missed += 1
        if client:
            break
        try:
            client, _ = listener.accept()
        except TimeoutError:
            continue
    with client:
        suspect = save(directory, worker, started, peaks, samples, missed, before)
        client.sendall(b"!" if suspect else b".")


def main():
    command = sys.argv[1]
    if command == "monitor":
        with socket.socket(fileno=int(sys.argv[2])) as listener:
            monitor(listener, int(sys.argv[3]), Path(sys.argv[4]), json.loads(sys.argv[5]))
        return

    with socket.socket(socket.AF_UNIX) as channel:
        if command == "start":
            os.umask(0o077)
            directory = Path(sys.argv[3])
            directory.mkdir(exist_ok=True)
            before = cache_sizes(directory.parent / "cache")
            channel.bind(ENDPOINT)
            channel.listen(1)
            fd = channel.fileno()
            subprocess.Popen(
                [
                    sys.executable,
                    "-I",
                    __file__,
                    "monitor",
                    str(fd),
                    *sys.argv[2:],
                    json.dumps(before),
                ],
                pass_fds=(fd,),
                start_new_session=True,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        elif command == "finish" and Path(ENDPOINT).is_socket():
            channel.settimeout(5)
            channel.connect(ENDPOINT)
            status = channel.recv(1)
            Path(ENDPOINT).unlink()
            if status == b"!":
                print("疑似重复下载，详见 Runner 本地观测报告")
            elif status != b".":
                raise RuntimeError("未能保存任务指标")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError):
        sys.exit(1)
