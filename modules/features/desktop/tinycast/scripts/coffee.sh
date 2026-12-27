#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
用法: coffee <toggle|timer|status> [分钟数]

管理 macOS 防休眠（caffeinate）：切换开关、定时防休眠或查看状态。
EOF
}

if [[ $# -eq 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
  usage
  exit 0
fi

if [[ $# -lt 1 ]]; then
  usage >&2
  exit 64
fi

pid_file="${TMPDIR:-/tmp}/tinycast-coffee.pid"

running_pid() {
  if [[ ! -f "$pid_file" ]]; then
    return 1
  fi
  local pid
  pid="$(cat "$pid_file" 2>/dev/null || true)"
  if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
    rm -f "$pid_file"
    return 1
  fi
  if kill -0 "$pid" 2>/dev/null && ps -p "$pid" -o comm= 2>/dev/null | grep -q 'caffeinate'; then
    printf '%s\n' "$pid"
    return 0
  fi
  rm -f "$pid_file"
  return 1
}

stop_coffee() {
  local pid
  if pid="$(running_pid)"; then
    kill "$pid" 2>/dev/null || true
    rm -f "$pid_file"
    return 0
  fi
  return 1
}

start_coffee() {
  nohup /usr/bin/caffeinate -di "$@" </dev/null >/dev/null 2>&1 &
  local pid=$!
  printf '%s\n' "$pid" > "$pid_file"
  printf '%s\n' "$pid"
}

subcommand=$1
shift

case "$subcommand" in
  toggle)
    if [[ $# -ne 0 ]]; then
      usage >&2
      exit 64
    fi
    if stop_coffee; then
      printf '已关闭防休眠\n'
    else
      pid="$(start_coffee)"
      printf '已开启防休眠（PID %s）\n' "$pid"
    fi
    ;;
  timer)
    if [[ $# -ne 1 || ! "$1" =~ ^[1-9][0-9]*$ ]]; then
      printf '请输入正整数分钟数\n' >&2
      exit 64
    fi
    minutes=$1
    seconds=$((minutes * 60))
    stop_coffee || true
    pid="$(start_coffee -t "$seconds")"
    printf '已开启定时防休眠：%s 分钟（PID %s）\n' "$minutes" "$pid"
    ;;
  status)
    if [[ $# -ne 0 ]]; then
      usage >&2
      exit 64
    fi
    if pid="$(running_pid)"; then
      printf '防休眠运行中（PID %s）\n' "$pid"
    else
      printf '防休眠未开启\n'
    fi
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac
