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
if [[ $# -eq 2 && -n "$2" ]]; then
  input=$2
else
  input="$(/usr/bin/pbpaste)"
fi

if [[ -z "$input" ]]; then
  printf '输入与剪贴板均为空\n' >&2
  exit 1
fi

case "$mode" in
  encode)
    output="$(printf '%s' "$input" | /usr/bin/base64)"
    ;;
  decode)
    if ! output="$(printf '%s' "$input" | /usr/bin/base64 -D 2>/dev/null)"; then
      printf '无效的 Base64 内容\n' >&2
      exit 1
    fi
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac

printf '%s' "$output" | /usr/bin/pbcopy
printf '%s\n' "$output"
