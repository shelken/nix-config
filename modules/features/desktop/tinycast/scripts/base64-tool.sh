#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
用法: base64-tool <encode|decode> [文本]

对参数文本（留空时读取剪贴板）执行 Base64 编解码，结果写回剪贴板并输出。
EOF
}

if [[ $# -eq 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
  usage
  exit 0
fi

if [[ $# -lt 1 || $# -gt 2 ]]; then
  usage >&2
  exit 64
fi

mode=$1
in_tmp="$(mktemp "${TMPDIR:-/tmp}/tinycast-base64-in.XXXXXX")"
out_tmp="$(mktemp "${TMPDIR:-/tmp}/tinycast-base64-out.XXXXXX")"
trap 'rm -f "$in_tmp" "$out_tmp"' EXIT

if [[ $# -eq 2 && -n "$2" ]]; then
  printf '%s' "$2" > "$in_tmp"
else
  /usr/bin/pbpaste > "$in_tmp"
fi

if [[ ! -s "$in_tmp" ]]; then
  printf '输入与剪贴板均为空\n' >&2
  exit 1
fi

case "$mode" in
  encode)
    /usr/bin/base64 < "$in_tmp" | tr -d '\n' > "$out_tmp"
    ;;
  decode)
    compact="$(tr -d '[:space:]' < "$in_tmp")"
    if [[ -z "$compact" || $((${#compact} % 4)) -ne 0 || ! "$compact" =~ ^[A-Za-z0-9+/]+={0,2}$ ]]; then
      printf '无效的 Base64 内容\n' >&2
      exit 1
    fi
    if ! printf '%s' "$compact" | /usr/bin/base64 -D > "$out_tmp" 2>/dev/null; then
      printf '无效的 Base64 内容\n' >&2
      exit 1
    fi
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac

/usr/bin/pbcopy < "$out_tmp"
cat "$out_tmp"
