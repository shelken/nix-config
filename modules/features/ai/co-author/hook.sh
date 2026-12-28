#!/bin/sh
set -eu

msg_file="${1-}"
if [ -z "$msg_file" ] || [ ! -r "$msg_file" ]; then
  exit 0
fi

has_claude_model=0
if [ -n "${AGENT_MODEL_NAME-}" ] || [ -n "${AGENT_MODEL-}" ] || [ -n "${ANTHROPIC_MODEL-}" ]; then
  has_claude_model=1
fi

has_any_model=0
if [ "$has_claude_model" -eq 1 ] || [ -n "${PI_MODEL_NAME-}" ] || [ -n "${PI_MODEL-}" ] \
  || [ -n "${OPENAI_MODEL-}" ] || [ -n "${GEMINI_MODEL-}" ]; then
  has_any_model=1
fi

triggered=0
if [ "${AGENT_HARNESS-}" = "omp" ] || [ -n "${OMPCODE-}" ]; then
  if [ -n "${PI_SESSION_ID-}" ] && [ -n "${PI_TOOL_CALL_ID-}" ] \
    && [ -n "${PI_SESSION_FILE-}" ] && [ -r "${PI_SESSION_FILE-}" ]; then
    triggered=1
  fi
elif [ "${AGENT_HARNESS-}" = "pi" ]; then
  if [ -n "${PI_SESSION_ID-}" ] && [ -n "${PI_MODEL-}" ]; then
    triggered=1
  fi
elif [ -n "${PI_SESSION_ID-}" ] && [ -n "${PI_MODEL-}" ]; then
  triggered=1
elif [ -n "${PI_SESSION_ID-}" ] && [ -n "${PI_TOOL_CALL_ID-}" ] \
  && [ -n "${PI_SESSION_FILE-}" ] && [ -r "${PI_SESSION_FILE-}" ]; then
  triggered=1
elif [ -n "${CLAUDECODE-}" ] && [ "$has_claude_model" -eq 1 ]; then
  triggered=1
elif [ "$has_any_model" -eq 1 ] \
  && { [ -n "${CODEX_SANDBOX-}" ] || [ -n "${CODEX_THREAD_ID-}" ] \
    || [ -n "${OPENCODE-}" ] || [ -n "${ANTIGRAVITY_CONVERSATION_ID-}" ] \
    || [ -n "${AGENT_HARNESS-}" ]; }; then
  triggered=1
fi

if [ "$triggered" -eq 0 ]; then
  exit 0
fi

resolver="${AGENT_CO_AUTHOR_RESOLVER-}"
if [ -z "$resolver" ]; then
  script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || exit 0
  resolver="$script_dir/resolve_trailer.py"
fi

python_bin="${AGENT_CO_AUTHOR_PYTHON:-python3}"
if [ ! -r "$resolver" ] || ! command -v "$python_bin" >/dev/null 2>&1; then
  exit 0
fi

"$python_bin" -I "$resolver" "$@" >/dev/null 2>&1 || true
exit 0
