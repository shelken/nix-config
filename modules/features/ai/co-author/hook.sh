#!/bin/sh
if [ "$#" -lt 1 ] || [ ! -f "$1" ] || [ ! -w "$1" ]; then
  exit 0
fi

if [ -z "${PI_SESSION_ID:-}" ] && [ -z "${ANTIGRAVITY_AGENT:-}" ]; then
  exit 0
fi

script="${CO_AUTHOR_SCRIPT:-${0%/*}/co_author.py}"
python3 -I "$script" "$@" || true
exit 0
