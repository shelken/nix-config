#!/usr/bin/env python3
import json
import os
import re
import sqlite3
import subprocess
import sys
import urllib.parse
from pathlib import Path

HARNESS_VERSION_ENVS: dict[str, tuple[str, ...]] = {
    "claude": ("CLAUDE_CODE_VERSION", "CLAUDE_VERSION"),
    "agy": ("AGY_VERSION", "ANTIGRAVITY_VERSION"),
}

HARNESS_BINARIES: dict[str, tuple[str, ...]] = {
    "omp": ("omp",),
    "pi": ("pi",),
    "claude": ("claude",),
    "codex": ("codex",),
    "opencode": ("opencode",),
    "agy": ("agy", "antigravity"),
}

HARNESS_MISE_TOOLS: dict[str, tuple[str, ...]] = {
    "omp": ("npm-oh-my-pi-pi-coding-agent", "omp"),
    "pi": ("npm-earendil-works-pi-coding-agent", "pi"),
    "claude": ("claude-code", "npm-anthropic-ai-claude-code", "claude"),
    "codex": ("npm-openai-codex", "codex"),
    "opencode": ("opencode", "npm-opencode-ai"),
    "agy": ("antigravity-cli", "agy"),
}

VERSION_TOKEN_RE = re.compile(r"^v?\d+(?:\.\d+)*(?:[-+._][A-Za-z0-9._-]+)?$")
NEWLINE_RE = re.compile(r"(?:\r\n|\r|\n)+")
CO_AUTHOR_LINE_RE = re.compile(r"(?im)^Co-Authored-By:")
SAFE_PROVIDER_RE = re.compile(r"^[A-Za-z0-9._-]+$")


def env_str(name: str) -> str:
    return os.environ.get(name, "").strip()


def sanitize_value(value: str) -> str:
    return NEWLINE_RE.sub(" ", value).strip()


def is_readable_file(path_str: str) -> bool:
    if not path_str:
        return False
    try:
        p = Path(path_str)
        return p.is_file() and os.access(p, os.R_OK)
    except OSError:
        return False


def detect_harness() -> str:
    explicit = env_str("AGENT_HARNESS")
    if explicit:
        return explicit
    if env_str("OMPCODE"):
        return "omp"
    has_session = bool(env_str("PI_SESSION_ID"))
    has_pi_model = bool(env_str("PI_MODEL"))
    has_tool_call = bool(env_str("PI_TOOL_CALL_ID"))
    if has_session and has_pi_model:
        return "pi"
    if has_session and has_tool_call:
        return "omp"
    if env_str("CLAUDECODE"):
        return "claude"
    if env_str("CODEX_SANDBOX") or env_str("CODEX_THREAD_ID"):
        return "codex"
    if env_str("OPENCODE"):
        return "opencode"
    if env_str("ANTIGRAVITY_CONVERSATION_ID"):
        return "agy"
    return ""


def is_triggered(harness: str) -> bool:
    if not harness:
        return False
    if harness == "omp" or env_str("OMPCODE"):
        return bool(
            env_str("PI_SESSION_ID")
            and env_str("PI_TOOL_CALL_ID")
            and is_readable_file(env_str("PI_SESSION_FILE"))
        )
    if harness == "pi":
        return bool(env_str("PI_SESSION_ID") and env_str("PI_MODEL"))
    if harness == "claude":
        return bool(
            env_str("CLAUDECODE")
            and not env_str("OMPCODE")
            and (env_str("AGENT_MODEL_NAME") or env_str("AGENT_MODEL") or env_str("ANTHROPIC_MODEL"))
        )
    has_explicit_model = bool(
        env_str("AGENT_MODEL_NAME")
        or env_str("PI_MODEL_NAME")
        or env_str("AGENT_MODEL")
        or env_str("PI_MODEL")
        or env_str("ANTHROPIC_MODEL")
        or env_str("OPENAI_MODEL")
        or env_str("GEMINI_MODEL")
    )
    if not has_explicit_model:
        return False
    return bool(
        env_str("CODEX_SANDBOX")
        or env_str("CODEX_THREAD_ID")
        or env_str("OPENCODE")
        or env_str("ANTIGRAVITY_CONVERSATION_ID")
        or env_str("AGENT_HARNESS")
    )


def split_provider_model(provider: str, model: str) -> tuple[str, str]:
    clean_provider = provider.strip()
    clean_model = model.strip()
    if not clean_provider and "/" in clean_model:
        head, tail = clean_model.split("/", 1)
        if head.strip() and tail.strip():
            return head.strip(), tail.strip()
    return clean_provider, clean_model


def record_has_tool_call(obj: dict, tool_call_id: str) -> bool:
    msg = obj.get("message")
    target = msg if isinstance(msg, dict) else obj
    if target.get("role") != "assistant":
        return False
    content = target.get("content")
    if not isinstance(content, list):
        return False
    for block in content:
        if not isinstance(block, dict):
            continue
        if block.get("type") in ("toolCall", "tool_use") and block.get("id") == tool_call_id:
            return True
    return False


def extract_model_from_record(obj: dict) -> tuple[str, str]:
    msg = obj.get("message")
    if isinstance(msg, dict) and msg.get("role") == "assistant":
        model = msg.get("model") or msg.get("modelId")
        provider = msg.get("provider") or obj.get("provider") or ""
        if isinstance(model, str) and model.strip():
            return split_provider_model(provider if isinstance(provider, str) else "", model)
    if obj.get("role") == "assistant":
        model = obj.get("model") or obj.get("modelId")
        provider = obj.get("provider") or ""
        if isinstance(model, str) and model.strip():
            return split_provider_model(provider if isinstance(provider, str) else "", model)
    if obj.get("type") == "model_change":
        model = obj.get("modelId") or obj.get("model")
        provider = obj.get("provider") or ""
        if isinstance(model, str) and model.strip():
            return split_provider_model(provider if isinstance(provider, str) else "", model)
    return "", ""


def read_session_tail_model(session_path: Path, tool_call_id: str) -> tuple[str, str]:
    try:
        size = session_path.stat().st_size
    except OSError:
        return "", ""
    if size <= 0:
        return "", ""

    want_tool_call_id = (
        tool_call_id if (tool_call_id and not tool_call_id.startswith("prelude-commit-")) else ""
    )
    want_bytes = want_tool_call_id.encode("utf-8") if want_tool_call_id else b""
    chunk_size = 262144
    max_chunk = 16 * 1024 * 1024
    end = size
    carry = b""
    fallback: tuple[str, str] = ("", "")
    try:
        with session_path.open("rb") as fp:
            while end > 0:
                start = max(0, end - chunk_size)
                fp.seek(start)
                chunk = fp.read(end - start)
                buf = chunk + carry
                lines = buf.splitlines()
                if start > 0 and lines:
                    carry = lines[0]
                    scan_lines = lines[1:]
                else:
                    carry = b""
                    scan_lines = lines
                for raw_line in reversed(scan_lines):
                    may_match_tool = bool(want_bytes and want_bytes in raw_line)
                    may_be_fallback = (not fallback[1]) and (
                        b"assistant" in raw_line or b"model_change" in raw_line
                    )
                    if not may_match_tool and not may_be_fallback:
                        continue
                    stripped = raw_line.lstrip()
                    if not stripped.startswith(b"{"):
                        continue
                    try:
                        obj = json.loads(stripped.decode("utf-8", errors="replace"))
                    except ValueError:
                        continue
                    if not isinstance(obj, dict):
                        continue
                    if may_match_tool and record_has_tool_call(obj, want_tool_call_id):
                        matched = extract_model_from_record(obj)
                        if matched[1]:
                            return matched
                    if may_be_fallback:
                        candidate = extract_model_from_record(obj)
                        if candidate[1]:
                            fallback = candidate
                            if not want_tool_call_id:
                                return fallback
                end = start
                if chunk_size < max_chunk:
                    chunk_size = min(chunk_size * 4, max_chunk)
    except OSError:
        return fallback
    return fallback


def append_existing_dir(target: list[Path], seen: set[Path], candidate: Path) -> None:
    try:
        if not candidate.is_dir():
            return
        resolved = candidate.resolve()
    except OSError:
        return
    if resolved in seen:
        return
    seen.add(resolved)
    target.append(candidate)


def resolve_agent_dirs(harness: str) -> tuple[list[Path], list[Path]]:
    session_dir: Path | None = None
    session_file = env_str("PI_SESSION_FILE")
    if session_file:
        path = Path(session_file)
        for parent in path.parents:
            if parent.name == "sessions":
                candidate = parent.parent
                if candidate.is_dir():
                    session_dir = candidate
                break

    explicit_dir_str = env_str("PI_CODING_AGENT_DIR")
    explicit_dir = Path(explicit_dir_str) if explicit_dir_str else None
    sb_config_str = env_str("SB_CONFIG_DIR")
    sb_config = Path(sb_config_str) if sb_config_str else None
    xdg_data_str = env_str("XDG_DATA_HOME")
    xdg_data = Path(xdg_data_str) if xdg_data_str else None
    home_str = env_str("HOME")
    home_dir = Path(home_str) if home_str else None

    config_dirs: list[Path] = []
    config_seen: set[Path] = set()
    if explicit_dir is not None:
        append_existing_dir(config_dirs, config_seen, explicit_dir)
    if sb_config is not None:
        if harness == "omp":
            append_existing_dir(config_dirs, config_seen, sb_config / ".omp" / "agent")
        elif harness == "pi":
            append_existing_dir(config_dirs, config_seen, sb_config / ".pi" / "agent")
    if session_dir is not None:
        append_existing_dir(config_dirs, config_seen, session_dir)
    if home_dir is not None:
        if harness == "omp":
            append_existing_dir(config_dirs, config_seen, home_dir / ".omp" / "agent")
        elif harness == "pi":
            append_existing_dir(config_dirs, config_seen, home_dir / ".pi" / "agent")

    data_dirs: list[Path] = []
    data_seen: set[Path] = set()
    if session_dir is not None:
        append_existing_dir(data_dirs, data_seen, session_dir)
    if harness == "omp" and xdg_data is not None:
        append_existing_dir(data_dirs, data_seen, xdg_data / "omp")
    if explicit_dir is not None:
        append_existing_dir(data_dirs, data_seen, explicit_dir)
    if sb_config is not None:
        if harness == "omp":
            append_existing_dir(data_dirs, data_seen, sb_config / ".omp" / "agent")
        elif harness == "pi":
            append_existing_dir(data_dirs, data_seen, sb_config / ".pi" / "agent")
    if home_dir is not None:
        if harness == "omp":
            append_existing_dir(data_dirs, data_seen, home_dir / ".omp" / "agent")
        elif harness == "pi":
            append_existing_dir(data_dirs, data_seen, home_dir / ".pi" / "agent")

    return config_dirs, data_dirs


def merge_dirs(primary: list[Path], secondary: list[Path]) -> list[Path]:
    merged: list[Path] = []
    seen: set[Path] = set()
    for d in (*primary, *secondary):
        append_existing_dir(merged, seen, d)
    return merged


def match_model_list(models: object, model_id: str) -> str:
    if not isinstance(models, list):
        return ""
    lower_target = model_id.lower()
    ci_match = ""
    for item in models:
        if not isinstance(item, dict):
            continue
        item_id = item.get("id")
        item_name = item.get("name")
        if not isinstance(item_id, str) or not isinstance(item_name, str):
            continue
        clean_name = item_name.strip()
        if not clean_name:
            continue
        if item_id == model_id:
            return clean_name
        if not ci_match and item_id.lower() == lower_target:
            ci_match = clean_name
    return ci_match


def match_model_overrides(overrides: object, model_id: str) -> str:
    if not isinstance(overrides, dict):
        return ""
    lower_target = model_id.lower()
    ci_match = ""
    for key, val in overrides.items():
        if not isinstance(key, str) or not isinstance(val, dict):
            continue
        raw_name = val.get("name")
        if not isinstance(raw_name, str) or not raw_name.strip():
            continue
        clean_name = raw_name.strip()
        if key == model_id:
            return clean_name
        if not ci_match and key.lower() == lower_target:
            ci_match = clean_name
    return ci_match


def lookup_models_json(path: Path, provider: str, model_id: str) -> str:
    if not path.is_file():
        return ""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    if not isinstance(data, dict):
        return ""
    providers = data.get("providers")
    if isinstance(providers, dict):
        ordered: list[object] = []
        if provider and provider in providers:
            ordered.append(providers[provider])
        for key, val in providers.items():
            if not (provider and key == provider):
                ordered.append(val)
        for entry in ordered:
            if not isinstance(entry, dict):
                continue
            found = match_model_overrides(entry.get("modelOverrides"), model_id)
            if found:
                return found
            found = match_model_list(entry.get("models"), model_id)
            if found:
                return found
    return match_model_list(data.get("models"), model_id)


def lookup_provider_models_cache(data_dir: Path, provider: str, model_id: str) -> str:
    if not provider or provider in (".", "..") or not SAFE_PROVIDER_RE.match(provider):
        return ""
    cache_file = data_dir / "cache" / "provider-models" / f"{provider}.json"
    if not cache_file.is_file():
        return ""
    try:
        data = json.loads(cache_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    if isinstance(data, list):
        return match_model_list(data, model_id)
    if isinstance(data, dict):
        return match_model_list(data.get("models"), model_id)
    return ""


def lookup_models_registry(data_dir: Path, provider: str, model_id: str) -> str:
    registry_file = data_dir / "cache" / "models-registry.json"
    if not registry_file.is_file():
        return ""
    try:
        parsed = json.loads(registry_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    if not isinstance(parsed, dict):
        return ""
    catalog = parsed.get("data")
    if not isinstance(catalog, dict):
        return ""

    ordered_entries: list[dict] = []
    seen_keys: set[str] = set()
    preferred_keys: list[str] = []
    if provider:
        preferred_keys.append(provider)
    if "/" in model_id:
        prefix = model_id.split("/", 1)[0].strip()
        if prefix:
            preferred_keys.append(prefix)
    for key in preferred_keys:
        if key in catalog and key not in seen_keys and isinstance(catalog[key], dict):
            ordered_entries.append(catalog[key])
            seen_keys.add(key)
    for key, val in catalog.items():
        if key not in seen_keys and isinstance(val, dict):
            ordered_entries.append(val)

    tail_id = model_id.rsplit("/", 1)[-1] if "/" in model_id else ""
    lower_full = model_id.lower()
    lower_tail = tail_id.lower() if tail_id else ""

    ci_full_match = ""
    exact_tail_match = ""
    ci_tail_match = ""

    for entry in ordered_entries:
        models = entry.get("models")
        if not isinstance(models, dict):
            continue
        for key, item in models.items():
            if not isinstance(item, dict):
                continue
            raw_name = item.get("name")
            if not isinstance(raw_name, str) or not raw_name.strip():
                continue
            clean_name = raw_name.strip()
            item_ids: list[str] = []
            if isinstance(key, str) and key:
                item_ids.append(key)
            item_id = item.get("id")
            if isinstance(item_id, str) and item_id and item_id not in item_ids:
                item_ids.append(item_id)
            for candidate_id in item_ids:
                if candidate_id == model_id:
                    return clean_name
                lower_cand = candidate_id.lower()
                if not ci_full_match and lower_cand == lower_full:
                    ci_full_match = clean_name
                if tail_id:
                    if not exact_tail_match and candidate_id == tail_id:
                        exact_tail_match = clean_name
                    elif not ci_tail_match and lower_cand == lower_tail:
                        ci_tail_match = clean_name

    return ci_full_match or exact_tail_match or ci_tail_match


def lookup_models_store_json(path: Path, provider: str, model_id: str) -> str:
    if not path.is_file():
        return ""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    if isinstance(data, list):
        return match_model_list(data, model_id)
    if not isinstance(data, dict):
        return ""
    container = data.get("providers") if isinstance(data.get("providers"), dict) else data
    ordered: list[object] = []
    seen_keys: set[str] = set()
    if provider:
        if provider in container:
            ordered.append(container[provider])
            seen_keys.add(provider)
        prefix = f"{provider}:"
        for key, val in container.items():
            if key not in seen_keys and isinstance(key, str) and key.startswith(prefix):
                ordered.append(val)
                seen_keys.add(key)
    for key, val in container.items():
        if key not in seen_keys:
            ordered.append(val)
    for entry in ordered:
        if isinstance(entry, dict):
            found = match_model_list(entry.get("models"), model_id)
            if found:
                return found
        elif isinstance(entry, list):
            found = match_model_list(entry, model_id)
            if found:
                return found
    return ""


def strip_yaml_scalar(raw: str) -> str:
    s = raw.strip()
    if not s:
        return ""
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        return s[1:-1].strip()
    in_single = False
    in_double = False
    out_chars: list[str] = []
    for ch in s:
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            break
        out_chars.append(ch)
    cleaned = "".join(out_chars).strip()
    if len(cleaned) >= 2 and cleaned[0] == cleaned[-1] and cleaned[0] in ("'", '"'):
        return cleaned[1:-1].strip()
    return cleaned


def parse_yaml_kv(text: str) -> tuple[str, str] | None:
    if ":" not in text:
        return None
    key_part, val_part = text.split(":", 1)
    if val_part and not val_part[0].isspace():
        return None
    key = strip_yaml_scalar(key_part)
    if not key:
        return None
    return key, strip_yaml_scalar(val_part)


def lookup_models_yml(path: Path, provider: str, model_id: str) -> str:
    if not path.is_file():
        return ""
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return ""

    entries: list[tuple[str, str, str]] = []
    in_providers = False
    providers_indent = -1
    cur_provider = ""
    provider_indent = -1
    section = ""
    section_indent = -1
    override_id = ""
    override_indent = -1
    list_item_indent = -1
    list_item_id = ""
    list_item_name = ""

    def flush_list_item() -> None:
        nonlocal list_item_id, list_item_name
        if list_item_id and list_item_name:
            entries.append((cur_provider, list_item_id, list_item_name))
        list_item_id = ""
        list_item_name = ""

    for raw_line in lines:
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw_line) - len(raw_line.lstrip(" "))

        if not in_providers:
            kv = parse_yaml_kv(stripped)
            if kv and kv[0] == "providers" and kv[1] == "":
                in_providers = True
                providers_indent = indent
            continue

        if indent <= providers_indent:
            flush_list_item()
            in_providers = False
            continue

        if provider_indent == -1 or indent <= provider_indent:
            flush_list_item()
            kv = parse_yaml_kv(stripped)
            if kv and kv[1] == "":
                cur_provider = kv[0]
                provider_indent = indent
                section = ""
                section_indent = -1
                override_id = ""
                override_indent = -1
                list_item_indent = -1
            continue

        if section and indent <= section_indent:
            flush_list_item()
            section = ""
            section_indent = -1
            override_id = ""
            override_indent = -1
            list_item_indent = -1

        if not section:
            kv = parse_yaml_kv(stripped)
            if kv and kv[0] in ("modelOverrides", "models") and kv[1] == "":
                section = kv[0]
                section_indent = indent
            continue

        if section == "modelOverrides":
            if override_indent == -1 or indent <= override_indent:
                kv = parse_yaml_kv(stripped)
                if kv and kv[1] == "":
                    override_id = kv[0]
                    override_indent = indent
                else:
                    override_id = ""
                    override_indent = -1
            elif override_id:
                kv = parse_yaml_kv(stripped)
                if kv and kv[0] == "name" and kv[1]:
                    entries.append((cur_provider, override_id, kv[1]))
        elif section == "models":
            if stripped.startswith("- ") or stripped == "-":
                flush_list_item()
                list_item_indent = indent
                rest = stripped[1:].strip()
                kv = parse_yaml_kv(rest) if rest else None
                if kv:
                    if kv[0] == "id":
                        list_item_id = kv[1]
                    elif kv[0] == "name":
                        list_item_name = kv[1]
            elif list_item_indent != -1 and indent > list_item_indent:
                kv = parse_yaml_kv(stripped)
                if kv:
                    if kv[0] == "id":
                        list_item_id = kv[1]
                    elif kv[0] == "name":
                        list_item_name = kv[1]

    flush_list_item()

    lower_target = model_id.lower()
    exact_any = ""
    ci_provider = ""
    ci_any = ""
    for entry_provider, entry_id, entry_name in entries:
        same_provider = bool(provider) and entry_provider == provider
        if entry_id == model_id:
            if same_provider:
                return entry_name
            if not exact_any:
                exact_any = entry_name
        elif entry_id.lower() == lower_target:
            if same_provider and not ci_provider:
                ci_provider = entry_name
            elif not ci_any:
                ci_any = entry_name
    return ci_provider or exact_any or ci_any


def lookup_models_db(path: Path, provider: str, model_id: str) -> str:
    if not path.is_file():
        return ""
    conn = None
    try:
        uri = f"file:{urllib.parse.quote(str(path))}?mode=ro"
        conn = sqlite3.connect(uri, uri=True, timeout=0.05)
        queries: list[tuple[str, tuple[str, ...]]] = []
        if provider:
            queries.append(
                (
                    "SELECT models FROM model_cache "
                    "WHERE provider_id = ? OR provider_id LIKE ? || ':%' "
                    "ORDER BY updated_at DESC",
                    (provider, provider),
                )
            )
        queries.append(("SELECT models FROM model_cache ORDER BY updated_at DESC", ()))

        lower_target = model_id.lower()
        for sql, params in queries:
            ci_match = ""
            for (raw_models,) in conn.execute(sql, params):
                if not isinstance(raw_models, str):
                    continue
                try:
                    parsed = json.loads(raw_models)
                except ValueError:
                    continue
                if not isinstance(parsed, list):
                    continue
                for item in parsed:
                    if not isinstance(item, dict):
                        continue
                    item_id = item.get("id")
                    item_name = item.get("name")
                    if not isinstance(item_id, str) or not isinstance(item_name, str):
                        continue
                    clean_name = item_name.strip()
                    if not clean_name:
                        continue
                    if item_id == model_id:
                        return clean_name
                    if not ci_match and item_id.lower() == lower_target:
                        ci_match = clean_name
            if ci_match:
                return ci_match
    except (sqlite3.Error, OSError, ValueError):
        return ""
    finally:
        if conn is not None:
            try:
                conn.close()
            except sqlite3.Error:
                pass
    return ""


def lookup_display_name(
    config_dirs: list[Path],
    data_dirs: list[Path],
    provider: str,
    model_id: str,
) -> str:
    candidates: list[tuple[str, str]] = [(provider, model_id)]
    if not provider and "/" in model_id:
        head, tail = model_id.split("/", 1)
        if head.strip() and tail.strip():
            candidates.append((head.strip(), tail.strip()))

    all_config_first = merge_dirs(config_dirs, data_dirs)
    all_data_first = merge_dirs(data_dirs, config_dirs)

    for cand_provider, cand_id in candidates:
        for directory in all_config_first:
            name = lookup_models_json(directory / "models.json", cand_provider, cand_id)
            if name:
                return name
        for directory in all_config_first:
            name = lookup_models_yml(directory / "models.yml", cand_provider, cand_id)
            if name:
                return name
        for directory in all_config_first:
            name = lookup_models_store_json(directory / "models-store.json", cand_provider, cand_id)
            if name:
                return name
        for directory in all_data_first:
            name = lookup_provider_models_cache(directory, cand_provider, cand_id)
            if name:
                return name
        for directory in all_data_first:
            name = lookup_models_registry(directory, cand_provider, cand_id)
            if name:
                return name
        for directory in all_data_first:
            name = lookup_models_db(directory / "models.db", cand_provider, cand_id)
            if name:
                return name
    return ""


def resolve_model_display(
    harness: str,
    config_dirs: list[Path],
    data_dirs: list[Path],
) -> str:
    provider = env_str("AGENT_PROVIDER") or env_str("PI_PROVIDER")

    if harness == "omp":
        explicit_name = env_str("AGENT_MODEL_NAME") or env_str("PI_MODEL_NAME")
        if explicit_name:
            return explicit_name
        model_id = env_str("AGENT_MODEL")
        if not model_id:
            session_file = env_str("PI_SESSION_FILE")
            tool_call_id = env_str("PI_TOOL_CALL_ID")
            if session_file:
                sess_provider, sess_model = read_session_tail_model(Path(session_file), tool_call_id)
                if not provider:
                    provider = sess_provider
                model_id = sess_model
    elif harness == "pi":
        explicit_name = env_str("AGENT_MODEL_NAME") or env_str("PI_MODEL_NAME")
        if explicit_name:
            return explicit_name
        model_id = env_str("AGENT_MODEL") or env_str("PI_MODEL")
    elif harness == "claude":
        explicit_name = env_str("AGENT_MODEL_NAME")
        if explicit_name:
            return explicit_name
        model_id = env_str("AGENT_MODEL") or env_str("ANTHROPIC_MODEL")
    elif harness == "codex":
        explicit_name = env_str("AGENT_MODEL_NAME")
        if explicit_name:
            return explicit_name
        model_id = env_str("AGENT_MODEL") or env_str("OPENAI_MODEL")
    else:
        explicit_name = env_str("AGENT_MODEL_NAME") or env_str("PI_MODEL_NAME")
        if explicit_name:
            return explicit_name
        model_id = (
            env_str("AGENT_MODEL")
            or env_str("PI_MODEL")
            or env_str("ANTHROPIC_MODEL")
            or env_str("OPENAI_MODEL")
            or env_str("GEMINI_MODEL")
        )

    if not model_id:
        return ""

    if config_dirs or data_dirs:
        found = lookup_display_name(config_dirs, data_dirs, provider, model_id)
        if found:
            return found

    return model_id


def is_version_token(token: str) -> bool:
    return bool(token and VERSION_TOKEN_RE.match(token))


def read_package_json_version(directory: Path) -> str:
    pkg_json = directory / "package.json"
    if not pkg_json.is_file():
        return ""
    try:
        data = json.loads(pkg_json.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    if isinstance(data, dict):
        ver = data.get("version")
        if isinstance(ver, str) and ver.strip():
            return ver.strip()
    return ""


def version_from_real_binary(bin_path: Path) -> str:
    try:
        real_path = Path(os.path.realpath(bin_path))
    except OSError:
        real_path = bin_path

    parts = real_path.parts
    for idx, part in enumerate(parts):
        if part == "installs" and idx + 2 < len(parts):
            ver_part = parts[idx + 2]
            if is_version_token(ver_part):
                return ver_part

    cur = real_path.parent
    for _ in range(5):
        ver = read_package_json_version(cur)
        if ver:
            return ver
        parent = cur.parent
        if parent == cur or cur.name == "node_modules":
            break
        cur = parent
    return ""


def find_version_via_path(harness: str) -> str:
    raw_path = os.environ.get("PATH", "")
    if not raw_path:
        return ""
    bin_names = HARNESS_BINARIES.get(harness, (harness,))
    for raw_dir in raw_path.split(os.pathsep):
        if not raw_dir:
            continue
        dir_path = Path(raw_dir)
        if any(part in ("sec-wrappers", "shims") for part in dir_path.parts):
            continue
        for bin_name in bin_names:
            candidate = dir_path / bin_name
            try:
                if candidate.is_file() and os.access(candidate, os.X_OK):
                    ver = version_from_real_binary(candidate)
                    if ver:
                        return ver
            except OSError:
                continue
    return ""


def version_from_mise_tool_dir(tool_dir: Path) -> str:
    for link_name in ("latest", "global"):
        link_path = tool_dir / link_name
        try:
            if link_path.is_symlink():
                target = os.readlink(link_path)
                target_name = Path(target).name
                if is_version_token(target_name):
                    return target_name
                resolved = link_path.resolve()
                if is_version_token(resolved.name):
                    return resolved.name
                ver = read_package_json_version(resolved)
                if ver:
                    return ver
        except OSError:
            continue
    try:
        version_dirs = sorted(
            entry.name
            for entry in tool_dir.iterdir()
            if entry.is_dir() and not entry.is_symlink() and is_version_token(entry.name)
        )
        if version_dirs:
            return version_dirs[-1]
    except OSError:
        pass
    return ""


def find_version_via_mise_env(harness: str) -> str:
    installs_dirs: list[Path] = []
    mise_data = env_str("MISE_DATA_DIR")
    if mise_data:
        installs_dirs.append(Path(mise_data) / "installs")
    sb_mise_layer = env_str("SB_MISE_LAYER")
    if sb_mise_layer:
        installs_dirs.append(Path(sb_mise_layer) / "data" / "installs")
        installs_dirs.append(Path(sb_mise_layer) / "installs")
    xdg_data = env_str("XDG_DATA_HOME")
    if xdg_data:
        installs_dirs.append(Path(xdg_data) / "mise" / "installs")

    tool_names = HARNESS_MISE_TOOLS.get(harness, (harness,))
    for installs_dir in installs_dirs:
        if not installs_dir.is_dir():
            continue
        for tool_name in tool_names:
            tool_dir = installs_dir / tool_name
            if tool_dir.is_dir():
                ver = version_from_mise_tool_dir(tool_dir)
                if ver:
                    return ver
    return ""


def resolve_harness_version(harness: str) -> str:
    if not harness:
        return ""
    explicit = env_str("AGENT_HARNESS_VERSION")
    if explicit:
        return explicit
    norm_key = f"{harness.upper().replace('-', '_')}_VERSION"
    env_candidates = (norm_key,) + HARNESS_VERSION_ENVS.get(harness, ())
    for key in env_candidates:
        val = env_str(key)
        if val:
            return val
    return find_version_via_path(harness) or find_version_via_mise_env(harness)


def read_email_from_config_yml(path: Path) -> str:
    if not path.is_file():
        return ""
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return ""
    in_co_author = False
    base_indent = -1
    for raw_line in lines:
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw_line) - len(raw_line.lstrip(" "))
        if not in_co_author:
            kv = parse_yaml_kv(stripped)
            if kv and kv[0] == "coAuthor" and kv[1] == "":
                in_co_author = True
                base_indent = indent
            continue
        if indent <= base_indent:
            in_co_author = False
            continue
        kv = parse_yaml_kv(stripped)
        if kv and kv[0] == "email" and kv[1]:
            return kv[1]
    return ""


def read_email_from_settings_json(path: Path) -> str:
    if not path.is_file():
        return ""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return ""
    if isinstance(data, dict):
        co_author = data.get("coAuthor")
        if isinstance(co_author, dict):
            email = co_author.get("email")
            if isinstance(email, str) and email.strip():
                return email.strip()
    return ""


def resolve_email(config_dirs: list[Path]) -> str:
    for key in ("PI_CO_AUTHORED_BY_EMAIL", "CO_AUTHORED_BY_EMAIL"):
        val = env_str(key)
        if val:
            return val
    for directory in config_dirs:
        email = read_email_from_config_yml(directory / "config.yml")
        if email:
            return email
        email = read_email_from_settings_json(directory / "settings.json")
        if email:
            return email
    return env_str("AGENT_CO_AUTHOR_DEFAULT_EMAIL") or "hakase@ooooo.space"


def main() -> int:
    if len(sys.argv) < 2:
        return 0
    msg_file = Path(sys.argv[1])
    if not msg_file.is_file():
        return 0

    raw_harness = detect_harness()
    if not is_triggered(raw_harness):
        return 0

    if raw_harness == "claude":
        try:
            existing = msg_file.read_text(encoding="utf-8", errors="replace")
        except OSError:
            return 0
        if CO_AUTHOR_LINE_RE.search(existing):
            return 0

    config_dirs, data_dirs = resolve_agent_dirs(raw_harness)
    model_display = sanitize_value(resolve_model_display(raw_harness, config_dirs, data_dirs))
    if not model_display:
        return 0

    email = sanitize_value(resolve_email(config_dirs))
    if not email:
        return 0

    harness = sanitize_value(raw_harness)
    version = sanitize_value(resolve_harness_version(raw_harness)) if raw_harness else ""

    co_author_value = sanitize_value(f"{model_display} <{email}>")
    generated_by_value = sanitize_value(f"{harness} {version}".strip()) if harness else ""

    git_bin = env_str("AGENT_CO_AUTHOR_GIT") or "git"
    cmd = [
        git_bin,
        "-c",
        "trailer.co-authored-by.ifExists=addIfDifferent",
        "-c",
        "trailer.generated-by.ifExists=replace",
        "interpret-trailers",
        "--in-place",
        f"--trailer=Co-Authored-By: {co_author_value}",
    ]
    if generated_by_value:
        cmd.append(f"--trailer=Generated-By: {generated_by_value}")
    cmd.append(str(msg_file))

    try:
        subprocess.run(
            cmd,
            check=False,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        return 0
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        sys.exit(0)
