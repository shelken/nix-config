#!/bin/sh
if [ "$#" -lt 1 ] || [ ! -f "$1" ] || [ ! -w "$1" ]; then
  exit 0
fi

harness="${AGENT_HARNESS:-}"
if [ -z "$harness" ] && [ -n "${OMPCODE:-}" ]; then
  harness="omp"
elif [ -z "$harness" ] && [ -n "${AI_AGENT:-}" ]; then
  harness="$AI_AGENT"
elif [ -z "$harness" ] && [ -n "${PI_CODING_AGENT:-}" ]; then
  harness="pi"
elif [ -z "$harness" ] && [ -n "${PI_SESSION_ID:-}" ] && [ -n "${PI_MODEL:-}" ]; then
  harness="pi"
elif [ -z "$harness" ] && [ -n "${ANTIGRAVITY_AGENT:-}" ]; then
  harness="agy"
fi

case "$harness" in
  omp)
    [ -n "${PI_SESSION_ID:-}" ] && [ -n "${PI_TOOL_CALL_ID:-}" ] && [ -r "${PI_SESSION_FILE:-}" ] || exit 0
    ;;
  pi)
    [ -n "${PI_SESSION_ID:-}" ] && [ -n "${PI_MODEL:-}" ] || exit 0
    ;;
  agy)
    [ -n "${ANTIGRAVITY_AGENT:-}" ] && [ -n "${ANTIGRAVITY_CONVERSATION_ID:-}" ] && [ -n "${ANTIGRAVITY_APP_DATA_DIR:-}" ] || exit 0
    ;;
  *)
    exit 0
    ;;
esac

script="${CO_AUTHOR_SCRIPT:-${0%/*}/co_author.py}"
python3 -I "$script" "$1" || true
exit 0
