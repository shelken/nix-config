#!/usr/bin/env python3
import json
import os
import re
import subprocess
import sys
from pathlib import Path

VERSION_RE = re.compile(r"^v?(\d+(?:\.\d+)+(?:[-+][A-Za-z0-9._-]+)?)$")
CONV_ID_RE = re.compile(r"^[A-Za-z0-9-]+$")
CHUNK_SIZE = 65536


def env(name: str) -> str:
    return os.environ.get(name, "").strip()


def clean(value: str) -> str:
    return " ".join(value.split())


SCISSORS_RE = re.compile(r"^# -+ >8 -+$")


def detect_harness() -> str:
    if env("PI_MODEL") and (env("OMPCODE") or env("PI_TOOL_CALL_ID")):
        return ""
    explicit = env("AGENT_HARNESS").lower()
    if explicit == "pi" or (env("PI_SESSION_ID") and env("PI_MODEL")):
        return "pi"
    if env("ANTIGRAVITY_AGENT") and env("ANTIGRAVITY_CONVERSATION_ID") and env("ANTIGRAVITY_APP_DATA_DIR") and not env("PI_TOOL_CALL_ID"):
        return "agy"
    if explicit in ("omp", "agy"):
        return explicit
    if env("OMPCODE"):
        return "omp"
    if env("AI_AGENT").lower() == "pi" or env("PI_CODING_AGENT"):
        return "pi"
    return ""


def is_replaying() -> bool:
    if subprocess.run(["git", "rev-parse", "--verify", "-q", "CHERRY_PICK_HEAD"], capture_output=True, check=False).returncode == 0:
        return True
    proc = subprocess.run(["git", "rev-parse", "--git-path", "rebase-merge", "--git-path", "rebase-apply"], capture_output=True, text=True, check=False)
    return proc.returncode == 0 and any(line.strip() and Path(line.strip()).exists() for line in proc.stdout.splitlines())


def has_commit_body(msg_path: Path, source: str) -> bool:
    raw = msg_path.read_bytes()
    if source == "message":
        text = raw.decode("utf-8", errors="ignore")
    else:
        kept = []
        for line in raw.decode("utf-8", errors="ignore").splitlines(keepends=True):
            if SCISSORS_RE.match(line.rstrip("\r\n")):
                break
            kept.append(line)
        proc = subprocess.run(["git", "stripspace", "--strip-comments"], input="".join(kept).encode("utf-8"), capture_output=True, check=False)
        if proc.returncode != 0:
            return False
        text = proc.stdout.decode("utf-8", errors="ignore")
    return any(line.strip() and not line.lstrip().lower().startswith("signed-off-by:") for line in text.splitlines())


def normalize_model(model: str, provider: str = "", strip_first: bool = False) -> str:
    model = clean(model)
    provider = clean(provider)
    if not model:
        return ""
    if provider and model.startswith(f"{provider}/"):
        return model[len(provider) + 1 :]
    if (strip_first and "/" in model) or model.count("/") >= 2:
        return model.split("/", 1)[1]
    return model


def record_has_tool_call(obj: dict, tool_call_id: str) -> bool:
    content = obj.get("message", {}).get("content")
    if not isinstance(content, list):
        return False
    return any(
        isinstance(b, dict)
        and b.get("type") in ("toolCall", "tool_use")
        and b.get("id") == tool_call_id
        for b in content
    )


def extract_model(obj: dict) -> str:
    rec_type = obj.get("type")
    if rec_type == "message":
        msg = obj.get("message")
        if isinstance(msg, dict) and msg.get("role") == "assistant" and isinstance(msg.get("model"), str):
            provider = msg.get("provider") if isinstance(msg.get("provider"), str) else ""
            return normalize_model(msg["model"], provider)
    elif rec_type == "model_change":
        provider = obj.get("provider") if isinstance(obj.get("provider"), str) else ""
        model_id = obj.get("modelId")
        if isinstance(model_id, str) and model_id.strip():
            return normalize_model(model_id, provider)
        model = obj.get("model")
        if isinstance(model, str) and model.strip():
            return normalize_model(model, provider, strip_first=not provider)
    return ""


def iter_lines_reverse(path: Path):
    with path.open("rb") as fh:
        pos = fh.seek(0, os.SEEK_END)
        carry = b""
        while pos > 0:
            step = min(CHUNK_SIZE, pos)
            pos -= step
            fh.seek(pos)
            lines = (fh.read(step) + carry).split(b"\n")
            carry = lines[0]
            for raw in reversed(lines[1:]):
                if raw:
                    yield raw
        if carry:
            yield carry


def read_omp_model(session_path: Path, tool_call_id: str) -> str:
    target = tool_call_id.encode("utf-8")
    fallback = ""
    try:
        for raw in iter_lines_reverse(session_path):
            hit = target in raw
            if not hit and (fallback or (b'"assistant"' not in raw and b'"model_change"' not in raw)):
                continue
            try:
                obj = json.loads(raw.decode("utf-8", errors="ignore"))
            except json.JSONDecodeError:
                continue
            if not isinstance(obj, dict):
                continue
            model = extract_model(obj)
            if not model:
                continue
            if hit and record_has_tool_call(obj, tool_call_id):
                return model
            if not fallback:
                fallback = model
    except OSError:
        return ""
    return fallback


def read_agy_model(app_data_dir: str, conv_id: str) -> str:
    if not CONV_ID_RE.match(conv_id):
        return ""
    transcript = Path(app_data_dir) / "brain" / conv_id / ".system_generated" / "logs" / "transcript.jsonl"
    try:
        for raw in iter_lines_reverse(transcript):
            if b'"PLANNER_RESPONSE"' not in raw:
                continue
            try:
                obj = json.loads(raw.decode("utf-8", errors="ignore"))
            except json.JSONDecodeError:
                continue
            if isinstance(obj, dict) and obj.get("type") == "PLANNER_RESPONSE":
                model = obj.get("model")
                if isinstance(model, str) and model.strip():
                    return normalize_model(model)
    except OSError:
        return ""
    return ""


def find_version(cmd: str) -> str:
    if cmd == "agy":
        ls_ver = clean(env("ANTIGRAVITY_LS_VERSION"))
        if ls_ver:
            return ls_ver.removeprefix("cli-")
    for entry in os.environ.get("PATH", "").split(os.pathsep):
        if not entry:
            continue
        candidate = Path(entry) / cmd
        try:
            if not (candidate.is_file() and os.access(candidate, os.X_OK)):
                continue
            resolved = candidate.resolve()
        except OSError:
            continue
        if resolved.name == "mise":
            continue
        for part in reversed(resolved.parts[:-1]):
            match = VERSION_RE.match(part)
            if match:
                return match.group(1)
    return ""


def main() -> int:
    if len(sys.argv) < 2:
        return 0
    msg_path = Path(sys.argv[1])
    if not msg_path.is_file():
        return 0

    harness = detect_harness()
    if harness == "pi":
        if not (env("PI_SESSION_ID") and env("PI_MODEL")):
            return 0
        if (env("AI_AGENT").lower() == "pi" or env("PI_CODING_AGENT")) and not env(
            "PI_SESSION_FILE"
        ):
            return 0
        model = normalize_model(env("PI_MODEL"), env("PI_PROVIDER"))
    elif harness == "omp":
        session_file = env("PI_SESSION_FILE")
        tool_call_id = env("PI_TOOL_CALL_ID")
        if not (env("PI_SESSION_ID") and tool_call_id and session_file):
            return 0
        model = read_omp_model(Path(session_file), tool_call_id)
    elif harness == "agy":
        app_data_dir = env("ANTIGRAVITY_APP_DATA_DIR")
        conv_id = env("ANTIGRAVITY_CONVERSATION_ID")
        if not (env("ANTIGRAVITY_AGENT") and app_data_dir and conv_id):
            return 0
        model = read_agy_model(app_data_dir, conv_id)
    else:
        return 0

    if not model:
        return 0

    source = sys.argv[2] if len(sys.argv) >= 3 else ""
    email = clean(env("CO_AUTHOR_DEFAULT_EMAIL"))
    if not email or is_replaying() or not has_commit_body(msg_path, source):
        return 0

    trailers = []
    parsed = subprocess.run(
        ["git", "interpret-trailers", "--no-divider", "--parse", str(msg_path)],
        capture_output=True,
        text=True,
        check=False,
    )
    has_co_author = parsed.returncode == 0 and any(
        line.lower().startswith("co-authored-by:") for line in parsed.stdout.splitlines()
    )
    if not has_co_author:
        trailers.extend(["--trailer", f"Co-Authored-By: {model} <{email}>"])

    version = find_version(harness)
    generated_by = f"{harness} {version}" if version else harness
    trailers.extend(["--trailer", f"Generated-By: {generated_by}"])

    subprocess.run(["git", "interpret-trailers", "--no-divider", "--in-place", "--if-exists", "addIfDifferent", *trailers, str(msg_path)], check=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
