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


def volume_bytes(path):
    stats = os.statvfs(path)
    return (stats.f_blocks - stats.f_bfree) * stats.f_frsize


def cache_snapshot(names):
    sizes = {}
    for line in sys.stdin:
        size, _, path = line.rstrip("\n").partition("\t")
        name = Path(path).name
        if size.isdecimal() and name in names:
            sizes[name] = int(size) * 1024
    return sizes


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
    for index in range(len(large) - 2):
        smallest, _, largest = large[index : index + 3]
        if largest <= smallest * 1.1:
            return True
    return False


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


def save(directory, worker, report, peaks):
    if directory.is_symlink():
        raise ValueError("指标目录不能是符号链接")
    previous = history(directory, report["job"])
    report["network_bytes"] = summarize(peaks, previous)
    volume = report["volume_bytes"]
    volume["after"] = volume_bytes(directory)
    volume["delta"] = volume["after"] - volume["before"]
    if previous:
        report["previous_run"] = previous[0]["run"]
        report["seconds_change"] = round(report["seconds"] - previous[0]["seconds"], 2)
    path = directory / f"{report['run']}-{report['attempt']}-{worker}.json"
    with path.open("x") as output:
        print(json.dumps(report), file=output)
    return any(
        tool.get("similar_jobs") or tool.get("similar_processes")
        for tool in report["network_bytes"].values()
    )


def monitor(listener, worker, directory, report):
    peaks = {}
    listener.settimeout(2)
    client = None
    while True:
        os.kill(worker, 0)
        try:
            sample(worker, peaks)
            report["samples"] += 1
        except (subprocess.SubprocessError, OSError):
            report["missed_samples"] += 1
        if client:
            break
        try:
            client, _ = listener.accept()
        except TimeoutError:
            continue
    with client:
        report["seconds"] = round(time.monotonic() - report.pop("start"), 2)
        suspect = save(directory, worker, report, peaks)
        client.sendall(b"!" if suspect else b".")


def start(channel, worker, directory, names):
    os.umask(0o077)
    directory.mkdir(exist_ok=True)
    report = {
        "run": int(os.environ["GITHUB_RUN_ID"]),
        "attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]),
        "job": os.environ["GITHUB_JOB"],
        "samples": 0,
        "missed_samples": 0,
        "volume_bytes": {"before": volume_bytes(directory)},
        "start": time.monotonic(),
    }
    if snapshot := cache_snapshot(names):
        report["cache_before_gc_bytes"] = snapshot

    channel.bind(ENDPOINT)
    channel.listen(1)
    fd = channel.fileno()
    command = [sys.executable, "-I", __file__, "monitor", str(fd), worker, directory]
    subprocess.Popen(
        [*command, json.dumps(report)],
        pass_fds=(fd,),
        start_new_session=True,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def finish(channel):
    if not Path(ENDPOINT).is_socket():
        return
    channel.settimeout(10)
    channel.connect(ENDPOINT)
    status = channel.recv(1)
    Path(ENDPOINT).unlink()
    if status == b"!":
        print("疑似重复下载，详见 Runner 本地观测报告")
    elif status != b".":
        raise RuntimeError("未能保存任务指标")


def main():
    match sys.argv[1:]:
        case ["start", worker, directory, *names]:
            with socket.socket(socket.AF_UNIX) as channel:
                start(channel, worker, Path(directory), names)
        case ["monitor", fd, worker, directory, report]:
            with socket.socket(fileno=int(fd)) as listener:
                monitor(listener, int(worker), Path(directory), json.loads(report))
        case ["finish"]:
            with socket.socket(socket.AF_UNIX) as channel:
                finish(channel)
        case _:
            sys.exit(2)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError) as exc:
        print(f"runner-metrics: {type(exc).__name__}: {exc}", file=sys.stderr)
        sys.exit(1)
