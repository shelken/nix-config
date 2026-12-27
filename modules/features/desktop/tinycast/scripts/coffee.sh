#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
用法: coffee <toggle|timer|status> [小时] [分钟] [秒]

管理 macOS 防休眠（caffeinate）：切换开关、按小时/分钟/秒定时防休眠或查看状态。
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

state_file="${TMPDIR:-/tmp}/tinycast-coffee.state"

parse_nonneg_int() {
  local raw=${1:-}
  if [[ -z "$raw" ]]; then
    printf '0\n'
    return 0
  fi
  if [[ ! "$raw" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  printf '%d\n' "$((10#$raw))"
}

format_duration() {
  local total=$1
  local h=$((total / 3600))
  local m=$(((total % 3600) / 60))
  local s=$((total % 60))
  local parts=()
  (( h > 0 )) && parts+=("${h} 小时")
  (( m > 0 )) && parts+=("${m} 分钟")
  (( s > 0 )) && parts+=("${s} 秒")
  local IFS=' '
  printf '%s\n' "${parts[*]}"
}

read_running_state() {
  if [[ ! -f "$state_file" ]]; then
    return 1
  fi
  local pid until_epoch
  {
    read -r pid || true
    read -r until_epoch || true
  } < "$state_file"
  if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
    rm -f "$state_file"
    return 1
  fi
  if kill -0 "$pid" 2>/dev/null && ps -p "$pid" -o comm= 2>/dev/null | grep -q 'caffeinate'; then
    printf '%s %s\n' "$pid" "${until_epoch:-0}"
    return 0
  fi
  rm -f "$state_file"
  return 1
}

stop_coffee() {
  local state pid
  if state="$(read_running_state)"; then
    pid=${state%% *}
    kill "$pid" 2>/dev/null || true
    rm -f "$state_file"
    return 0
  fi
  return 1
}

start_coffee() {
  local until_epoch=$1
  shift
  nohup /usr/bin/caffeinate -di "$@" </dev/null >/dev/null 2>&1 &
  local pid=$!
  printf '%s\n%s\n' "$pid" "$until_epoch" > "$state_file"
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
      pid="$(start_coffee 0)"
      printf '已开启防休眠（PID %s）\n' "$pid"
    fi
    ;;
  timer)
    if [[ $# -lt 1 || $# -gt 3 ]]; then
      usage >&2
      exit 64
    fi
    h="$(parse_nonneg_int "${1:-}")" || { printf '小时必须为非负整数\n' >&2; exit 64; }
    m="$(parse_nonneg_int "${2:-}")" || { printf '分钟必须为非负整数\n' >&2; exit 64; }
    s="$(parse_nonneg_int "${3:-}")" || { printf '秒必须为非负整数\n' >&2; exit 64; }
    total=$((h * 3600 + m * 60 + s))
    if (( total <= 0 )); then
      printf '请至少填写一个大于 0 的时长（小时、分钟或秒）\n' >&2
      exit 64
    fi
    now="$(/bin/date +%s)"
    until_epoch=$((now + total))
    until_text="$(/bin/date -r "$until_epoch" '+%H:%M:%S')"
    duration_text="$(format_duration "$total")"
    stop_coffee || true
    pid="$(start_coffee "$until_epoch" -t "$total")"
    printf '已开启定时防休眠：%s（至 %s，PID %s）\n' "$duration_text" "$until_text" "$pid"
    ;;
  status)
    if [[ $# -ne 0 ]]; then
      usage >&2
      exit 64
    fi
    if state="$(read_running_state)"; then
      pid=${state%% *}
      until_epoch=${state#* }
      now="$(/bin/date +%s)"
      if [[ "$until_epoch" =~ ^[1-9][0-9]*$ ]] && (( until_epoch > now )); then
        remaining="$(format_duration $((until_epoch - now)))"
        until_text="$(/bin/date -r "$until_epoch" '+%H:%M:%S')"
        printf '防休眠运行中（剩余 %s，至 %s，PID %s）\n' "$remaining" "$until_text" "$pid"
      else
        printf '防休眠运行中（持续，PID %s）\n' "$pid"
      fi
    else
      printf '防休眠未开启\n'
    fi
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac
