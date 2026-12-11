#!/usr/bin/env bash
set -euo pipefail

log() { printf '[%s] %s\n' "$(date '+%F %T')" "$*" >&2; }
die() {
  log "failed: $*"
  exit 1
}

sha_upper() {
  printf '%s' "$1" | sha256sum | cut -d' ' -f1 | tr '[:lower:]' '[:upper:]'
}

json_ok() {
  jq -e '(.result? | tostring) as $r | ($r == "success" or $r == "0")' >/dev/null 2>&1 <<<"$1"
}

is_connected() {
  case "${1:-}" in
    ipv4_ipv6_connected | ipv4_connected | ipv6_connected) return 0 ;;
    *) return 1 ;;
  esac
}

usage() {
  cat <<'EOF'
f50: ZTE F50 网络控制 CLI

用法:
  f50 <status|reconnect|disconnect|connect> [参数]
  f50 [参数]   # 默认子命令 reconnect

凭据参数 (默认 ZTE_HOST=router-f50.lan，ZTE_PASSWORD 从 1Password 读取):
  --host <ip-or-host>                     覆盖 ZTE_HOST
  --password <password>                   覆盖 ZTE_PASSWORD

功能参数:
  --json                                  status 子命令以 JSON 格式输出
  --monthly-quota-gb <int>                状态页月流量上限回退值 (MONTHLY_QUOTA_GB)
  --help, -h                              显示帮助

示例:
  f50 status
  f50 status --json
  f50 reconnect
  f50 disconnect
  f50 connect
EOF
}

CMD="reconnect"
JSON_OUTPUT=0
ZTE_HOST="${ZTE_HOST:-}"
ZTE_PASSWORD="${ZTE_PASSWORD:-}"
HTTP_TIMEOUT="${HTTP_TIMEOUT:-10}"
WAIT_DISCONNECT="${WAIT_DISCONNECT:-15}"
WAIT_CONNECT="${WAIT_CONNECT:-20}"
MONTHLY_QUOTA_GB="${MONTHLY_QUOTA_GB:-}"
LOCK_DIR="${LOCK_DIR:-/tmp/f50-reconnect.lock}"

if [[ $# -gt 0 ]]; then
  case "$1" in
    reconnect | disconnect | connect | status)
      CMD="$1"
      shift
      ;;
    help | --help | -h)
      usage
      exit 0
      ;;
    -*) ;;
    *) die "invalid subcommand $1" ;;
  esac
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --help | -h)
      usage
      exit 0
      ;;
    --json)
      JSON_OUTPUT=1
      shift
      ;;
    --host)
      [[ $# -ge 2 ]] || die "--host requires a value"
      ZTE_HOST="$2"
      shift 2
      ;;
    --password)
      [[ $# -ge 2 ]] || die "--password requires a value"
      ZTE_PASSWORD="$2"
      shift 2
      ;;
    --monthly-quota-gb)
      [[ $# -ge 2 ]] || die "--monthly-quota-gb requires a value"
      MONTHLY_QUOTA_GB="$2"
      shift 2
      ;;
    *) die "unknown arg $1" ;;
  esac
done

[[ -n "$ZTE_HOST" && -n "$ZTE_PASSWORD" ]] || die "missing ZTE_HOST or ZTE_PASSWORD"

tmp_dir="$(mktemp -d)"
cookie_jar="${tmp_dir}/cookies.txt"
resp_file="${tmp_dir}/resp.json"
lock_held=0
cleanup() {
  [[ "$lock_held" -eq 1 ]] && rmdir "$LOCK_DIR" 2>/dev/null || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT INT TERM

if [[ "$CMD" != "status" ]]; then
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    log "ignored: ${CMD} already running"
    exit 0
  fi
  lock_held=1
fi

base="http://${ZTE_HOST}"
get_api="${base}/goform/goform_get_cmd_process"
set_api="${base}/goform/goform_set_cmd_process"

http_get() {
  local code
  code="$(
    curl -sS -m "$HTTP_TIMEOUT" \
      -A 'Mozilla/5.0' \
      -H "Referer: ${base}/index.html" \
      -H 'X-Requested-With: XMLHttpRequest' \
      -b "$cookie_jar" -c "$cookie_jar" \
      -o "$resp_file" -w '%{http_code}' \
      "$1"
  )" || return 1
  [[ "$code" == "200" ]] || {
    log "http=${code} body=$(tr -d '\n' <"$resp_file")"
    return 1
  }
  tr -d '\n' <"$resp_file"
}

get_json() {
  http_get "${get_api}?isTest=false&cmd=${1}&multi_data=1&_=$(($(date +%s) * 1000))"
}

post_json() {
  local code
  code="$(
    curl -sS -m "$HTTP_TIMEOUT" \
      -A 'Mozilla/5.0' \
      -H "Referer: ${base}/index.html" \
      -H 'X-Requested-With: XMLHttpRequest' \
      -H 'Accept: application/json, text/javascript, */*; q=0.01' \
      -H 'Accept-Language: zh' \
      -H 'Cache-Control: no-cache' \
      -H 'Content-Type: application/x-www-form-urlencoded; charset=UTF-8' \
      -H "Origin: ${base}" \
      -H 'Pragma: no-cache' \
      -H 'dnt: 1' \
      -H 'sec-gpc: 1' \
      -b "$cookie_jar" -c "$cookie_jar" \
      --data "$1" \
      -o "$resp_file" -w '%{http_code}' \
      "$set_api"
  )" || return 1
  [[ "$code" == "200" ]] || {
    log "http=${code} body=$(tr -d '\n' <"$resp_file")"
    return 1
  }
  tr -d '\n' <"$resp_file"
}

[[ "$CMD" == "status" ]] || log "step=login"
ld_json="$(http_get "${get_api}?isTest=false&cmd=LD&_=$(($(date +%s) * 1000))")" || die "failed to fetch LD token"
ld="$(jq -r '.LD // empty' <<<"$ld_json")"
[[ -n "$ld" ]] || die "missing LD token"

pwd_hash="$(sha_upper "$ZTE_PASSWORD")"
login_hash="$(sha_upper "${pwd_hash}${ld}")"
login_resp="$(post_json "isTest=false&goformId=LOGIN&user=admin&password=${login_hash}")" || die "login request failed"
json_ok "$login_resp" || die "login response ${login_resp:-empty}"

ver_json="$(get_json 'Language,cr_version,wa_inner_version')" || die "failed to fetch firmware version"
ad_seed="$(sha_upper "$(jq -r '(.wa_inner_version // "") + (.cr_version // "")' <<<"$ver_json")")"

with_ad() {
  local rd_json rd ad
  rd_json="$(get_json RD)" || die "failed to fetch RD token"
  rd="$(jq -r '.RD // empty' <<<"$rd_json")"
  [[ -n "$rd" ]] || die "missing RD token"
  ad="$(sha_upper "${ad_seed}${rd}")"
  printf '%s&AD=%s' "$1" "$ad"
}

ppp=""
rt=""
wan=""
read_status() {
  local s
  s="$(get_json 'realtime_time,ppp_status,wan_connect_status')" || return 1
  rt="$(jq -r '.realtime_time // empty' <<<"$s")"
  ppp="$(jq -r '.ppp_status // empty' <<<"$s")"
  wan="$(jq -r '.wan_connect_status // empty' <<<"$s")"
}

wait_state() {
  local target="$1" tries="$2" i=0
  while ((i < tries)); do
    i=$((i + 1))
    read_status || true
    log "step=wait_${target} attempt=${i} ppp_status=${ppp:-empty} realtime_time=${rt:-empty} wan=${wan:-empty}"
    if [[ "$target" == "disconnect" && "${ppp:-}" == "ppp_disconnected" ]]; then
      return 0
    fi
    if [[ "$target" == "connect" ]] && is_connected "${ppp:-}"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

do_disconnect() {
  local payload r
  log "step=disconnect submit"
  payload="$(with_ad 'isTest=false&notCallback=true&goformId=DISCONNECT_NETWORK')"
  r="$(post_json "$payload")" || die "disconnect request failed"
  log "step=disconnect response=${r:-empty}"
  json_ok "$r" || die "disconnect invalid response ${r:-empty}"
}

do_connect() {
  local payload r
  log "step=connect submit"
  payload="$(with_ad 'isTest=false&notCallback=true&goformId=CONNECT_NETWORK')"
  r="$(post_json "$payload")" || die "connect request failed"
  log "step=connect response=${r:-empty}"
  json_ok "$r" || die "connect invalid response ${r:-empty}"
}

do_status() {
  local fields s sta_json lan_json parsed core extra
  fields='ppp_status,network_type,network_provider,Operator,spn_name_data,signalbar,realtime_time,realtime_tx_thrpt,realtime_rx_thrpt,realtime_tx_bytes,realtime_rx_bytes,monthly_time,monthly_tx_bytes,monthly_rx_bytes,battery_vol_percent,wifi_access_sta_num,wan_lte_ca,ppp_dial_conn_fail_counter,sim_msisdn,msisdn,dial_mode,data_volume_limit_switch,data_volume_limit_size,data_volume_limit_unit,SSID1,wifi_chip1_ssid1_ssid,LocalDomain,lan_ipaddr,wan_ipaddr,ipv6_wan_ipaddr,wa_inner_version,cr_version,Z5g_rsrp,lte_rsrp,network_rssi'
  s="$(get_json "$fields")" || die "failed to fetch status"
  sta_json="$(get_json 'station_list' || printf '{}')"
  lan_json="$(get_json 'lan_station_list' || printf '{}')"

  parsed="$(
    jq -n \
      --argjson s "$s" \
      --argjson sta "$sta_json" \
      --argjson lan "$lan_json" \
      --arg quota_gb "$MONTHLY_QUOTA_GB" '
      def nonempty: if . == null then null else (tostring | gsub("\\\\/"; "/") | if . == "" or . == "unknown" then null else . end) end;
      def uint: nonempty | if . != null and test("^[0-9]+$") then tonumber else null end;
      def sint: nonempty | if . != null and test("^-?[0-9]+$") then tonumber else null end;
      def first_text($keys): reduce $keys[] as $k (null; . // ($s[$k] | nonempty));
      def first_sint($keys): reduce $keys[] as $k (null; . // ($s[$k] | sint));
      def quota_bytes:
        if ($s.data_volume_limit_switch | nonempty) == "1"
           and ($s.data_volume_limit_unit | nonempty) == "data"
           and (($s.data_volume_limit_size | nonempty) // "" | test("^[0-9]+_[0-9]+$")) then
          (($s.data_volume_limit_size | split("_")) | (.[0] | tonumber) * (.[1] | tonumber) * 1048576)
        elif ($quota_gb | test("^[0-9]+$")) then
          ($quota_gb | tonumber) * 1073741824
        else null end;
      def extract_devs:
        [(.station_list // .lan_station_list // [])[]? | select(type == "object") | {
          mac: (.mac_addr | nonempty),
          hostname: ((.hostname | nonempty) // "unknown"),
          ip: (.ip_addr | nonempty)
        } | select(.mac != null or .ip != null)];
      ($s.monthly_tx_bytes | uint) as $mtx |
      ($s.monthly_rx_bytes | uint) as $mrx |
      (if $mtx != null and $mrx != null then $mtx + $mrx else null end) as $used |
      quota_bytes as $qbytes |
      {
        operator: first_text(["network_provider", "Operator", "spn_name_data"]),
        network_type: ($s.network_type | nonempty),
        signal_bars: ($s.signalbar | uint),
        signal_dbm: first_sint(["Z5g_rsrp", "lte_rsrp", "network_rssi"]),
        ppp_status: ($s.ppp_status | nonempty),
        realtime_time: ($s.realtime_time | uint),
        sim_msisdn: first_text(["sim_msisdn", "msisdn"]),
        ssid: first_text(["wifi_chip1_ssid1_ssid", "SSID1"]),
        lan_domain: ($s.LocalDomain | nonempty),
        lan_ip: ($s.lan_ipaddr | nonempty),
        wan_ip: ($s.wan_ipaddr | nonempty),
        wan_ipv6: ($s.ipv6_wan_ipaddr | nonempty),
        firmware: first_text(["wa_inner_version", "cr_version"]),
        tx_bps: ($s.realtime_tx_thrpt | uint),
        rx_bps: ($s.realtime_rx_thrpt | uint),
        dial_mode: ($s.dial_mode | nonempty),
        lte_ca: ($s.wan_lte_ca | nonempty),
        wifi_clients: ($s.wifi_access_sta_num | uint),
        devices: ((($sta | extract_devs) + ($lan | extract_devs)) | unique_by([.mac, .ip, .hostname])),
        monthly_tx_bytes: $mtx,
        monthly_rx_bytes: $mrx,
        monthly_used_bytes: $used,
        monthly_quota_bytes: $qbytes,
        monthly_used_pct: (if $used != null and $qbytes != null and $qbytes > 0 then (($used * 1000 / $qbytes | round) / 10) else null end),
        monthly_time: ($s.monthly_time | uint),
        battery_pct: ($s.battery_vol_percent | uint),
        dial_failures: ($s.ppp_dial_conn_fail_counter | uint)
      }
    '
  )"

  if [[ "$JSON_OUTPUT" -eq 1 ]]; then
    printf '%s\n' "$parsed"
    return 0
  fi

  core="$(
    jq -r '
      def pad2: tostring | if length < 2 then "0" + . else . end;
      def fmt_dur: ((. / 3600 | floor | pad2) + ":" + ((. % 3600) / 60 | floor | pad2) + ":" + (. % 60 | floor | pad2));
      def net_gen: ascii_upcase | if contains("5G") or contains("NR") then "5G" elif contains("4G") or contains("LTE") then "4G" else . end;
      [
        (if .operator then "运营商: \(.operator)" else empty end),
        (if .network_type then "网络: \(.network_type | net_gen) (\(.network_type))" else empty end),
        (if .signal_bars != null then "信号: \(.signal_bars)/5" else empty end),
        (if .signal_dbm != null then "信号强度: \(.signal_dbm) dBm" else empty end),
        (if .ppp_status then "连接状态: \(.ppp_status)" else empty end),
        (if .realtime_time != null then "当前连接时长: \(.realtime_time | fmt_dur)" else empty end),
        (if .sim_msisdn then "SIM 号码: \(.sim_msisdn)" else empty end),
        (if .ssid then "网络名称: \(.ssid)" else empty end),
        (if .lan_domain then "局域网域名: \(.lan_domain)" else empty end),
        (if .lan_ip then "IP 地址: \(.lan_ip)" else empty end),
        (if .wan_ip then "WAN IP: \(.wan_ip)" else empty end),
        (if .wan_ipv6 then "WAN IPv6: \(.wan_ipv6)" else empty end),
        (if .firmware then "软件版本: \(.firmware)" else empty end)
      ] | if length == 0 then "暂无可用状态数据" else join("\n") end
    ' <<<"$parsed"
  )"

  extra="$(
    jq -r '
      def fmt_unit($units):
        def step($v; $i):
          if $v >= 1024 and $i < (($units | length) - 1) then step($v / 1024; $i + 1)
          else (((($v * 100) | round) / 100) | tostring) + " " + $units[$i] end;
        step(.; 0);
      def fmt_rate: fmt_unit(["B/s", "KiB/s", "MiB/s", "GiB/s"]);
      def fmt_bytes: fmt_unit(["B", "KiB", "MiB", "GiB", "TiB"]);
      [
        (if .tx_bps != null then "实时上行: \(.tx_bps | fmt_rate)" else empty end),
        (if .rx_bps != null then "实时下行: \(.rx_bps | fmt_rate)" else empty end),
        (if .dial_mode then "拨号模式: \(.dial_mode)" else empty end),
        (if .lte_ca then "LTE CA: \(.lte_ca)" else empty end),
        (if .wifi_clients != null then "Wi-Fi 接入数: \(.wifi_clients)" else empty end),
        (if (.devices | length) > 0 then
          "当前接入设备: \(.devices | length) 台\n设备列表:\n" +
          (.devices | to_entries | map("\(.key + 1). \(.value.hostname)\(if .value.ip then " (\(.value.ip))" else "" end)\(if .value.mac then " [\(.value.mac)]" else "" end)") | join("\n"))
        else empty end),
        (if .monthly_tx_bytes != null then "本月上行: \(.monthly_tx_bytes | fmt_bytes)" else empty end),
        (if .monthly_rx_bytes != null then "本月下行: \(.monthly_rx_bytes | fmt_bytes)" else empty end),
        (if .monthly_used_bytes != null then "本月总流量: \(.monthly_used_bytes | fmt_bytes)" else empty end),
        (if .monthly_quota_bytes != null then "月流量上限: \(.monthly_quota_bytes | fmt_bytes)" else empty end),
        (if .monthly_used_pct != null then "月流量进度: \(.monthly_used_pct)%" else empty end),
        (if .monthly_time != null then "月在线时长(秒): \(.monthly_time)" else empty end),
        (if .battery_pct != null then "电量: \(.battery_pct)" else empty end),
        (if .dial_failures != null then "拨号失败计数: \(.dial_failures)" else empty end)
      ] | join("\n")
    ' <<<"$parsed"
  )"

  if command -v gum >/dev/null 2>&1 && [[ -t 1 ]]; then
    gum style --border rounded --padding "1 2" --margin "1 0" "F50 Status" "$core"
    if [[ -n "$extra" ]]; then
      gum style --border rounded --padding "1 2" "$extra"
    fi
  else
    printf '%s\n' "F50 状态" "$core"
    if [[ -n "$extra" ]]; then
      printf '\n%s\n' "$extra"
    fi
  fi
}

case "$CMD" in
  status) do_status ;;
  disconnect)
    do_disconnect
    wait_state disconnect "$WAIT_DISCONNECT" || die "disconnect state timeout"
    ;;
  connect)
    do_connect
    wait_state connect "$WAIT_CONNECT" || die "connect state timeout"
    ;;
  reconnect)
    do_disconnect
    wait_state disconnect "$WAIT_DISCONNECT" || die "disconnect state timeout"
    do_connect
    wait_state connect "$WAIT_CONNECT" || die "connect state timeout"
    ;;
  *) die "invalid subcommand ${CMD}" ;;
esac

[[ "$CMD" == "status" ]] || log "accepted: mode=${CMD} ppp_status=${ppp:-unknown} realtime_time=${rt:-unknown}"
