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


def save(directory, worker, started, peaks, samples, missed):
    network = defaultdict(lambda: {"rx": 0, "tx": 0})
    for (name, _), (rx, tx) in peaks.items():
        network[name]["rx"] += rx
        network[name]["tx"] += tx
    report = {
        "run": int(os.environ["GITHUB_RUN_ID"]),
        "attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]),
        "job": os.environ["GITHUB_JOB"],
        "seconds": round(time.monotonic() - started, 2),
        "samples": samples,
        "missed_samples": missed,
        "network_bytes": network,
    }
    if directory.is_symlink():
        raise ValueError("指标目录不能是符号链接")
    path = directory / f"{report['run']}-{report['attempt']}-{worker}.json"
    with path.open("x") as output:
        print(json.dumps(report), file=output)
    cutoff = time.time() - 30 * 86400
    for old in directory.glob("*.json"):
        if re.fullmatch(r"\d+-\d+-\d+\.json", old.name) and old.lstat().st_mtime < cutoff:
            old.unlink()


def monitor(listener, worker, directory):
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
        save(directory, worker, started, peaks, samples, missed)
        client.sendall(b"ok")


def main():
    command = sys.argv[1]
    if command == "monitor":
        with socket.socket(fileno=int(sys.argv[2])) as listener:
            monitor(listener, int(sys.argv[3]), Path(sys.argv[4]))
        return

    with socket.socket(socket.AF_UNIX) as channel:
        if command == "start":
            os.umask(0o077)
            Path(sys.argv[3]).mkdir(exist_ok=True)
            channel.bind(ENDPOINT)
            channel.listen(1)
            fd = channel.fileno()
            subprocess.Popen(
                [sys.executable, "-I", __file__, "monitor", str(fd), *sys.argv[2:]],
                pass_fds=(fd,),
                start_new_session=True,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        elif command == "finish" and Path(ENDPOINT).is_socket():
            channel.settimeout(5)
            channel.connect(ENDPOINT)
            if channel.recv(2) != b"ok":
                raise RuntimeError("未能保存任务指标")
            Path(ENDPOINT).unlink()


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError, KeyError):
        sys.exit(1)
