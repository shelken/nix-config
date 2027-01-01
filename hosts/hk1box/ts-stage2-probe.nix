{
  config,
  lib,
  myvars,
  pkgs,
  ...
}:
let
  stateDir = "/var/lib/ts-stage2-probe";
  samplesFile = "${stateDir}/samples-v2.jsonl";
  tsTarget = myvars.networking.remoteTailscale.remoteIP;
  wgTarget = myvars.networking.remoteWireguard.remoteIP;
  activeTransport = myvars.networking.remoteTransport;
  tsExpectedActive = lib.boolToString (activeTransport == "ts");
  wgExpectedActive = lib.boolToString (activeTransport == "wg");
  peerHost = "vps-oc-arm";
  probeCount = "10";
  tcpPort = "4243";
  tsMtuPayload = "1238";
  wgMtuPayload = "1372";

  keepalive = pkgs.writeShellApplication {
    name = "ts-stage2-keepalive";
    runtimeInputs = [ pkgs.iputils ];
    text = ''
      ping -c 1 -W 2 -s 16 "${tsTarget}" >/dev/null 2>&1 || true
    '';
  };

  probe = pkgs.writeShellApplication {
    name = "ts-stage2-probe";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.iputils
      pkgs.jq
      config.services.tailscale.package
    ];
    text = ''
      query_peer() {
        local status_json out
        if ! status_json=$(tailscale status --json 2>/dev/null) || [ -z "$status_json" ]; then
          printf '{"query_ok":false,"peer_found":null,"cur_addr":null,"relay":null,"active":null,"online":null}'
          return 0
        fi
        if ! out=$(
          printf '%s\n' "$status_json" \
            | jq -ce --arg host "${peerHost}" --arg ip "${tsTarget}" '
                if type != "object" then error("invalid status payload") else . end
                | ([.Peer[]? | select(.HostName == $host or ((.TailscaleIPs // []) | index($ip)))] | first) as $p
                | if $p == null then
                    {query_ok: true, peer_found: false, cur_addr: null, relay: null, active: null, online: null}
                  else
                    {
                      query_ok: true,
                      peer_found: true,
                      cur_addr: ($p.CurAddr // ""),
                      relay: ($p.Relay // ""),
                      active: ($p.Active // false),
                      online: ($p.Online // false)
                    }
                  end
              ' 2>/dev/null
        ); then
          printf '{"query_ok":false,"peer_found":null,"cur_addr":null,"relay":null,"active":null,"online":null}'
          return 0
        fi
        printf '%s' "$out"
      }

      parse_ping() {
        local file="$1"
        local rc="$2"
        local count="$3"
        local found tx rx loss rtt_min rtt_avg rtt_max rtt_mdev rtts_json err
        read -r found tx rx loss < <(
          awk '
            /packets transmitted/ {
              tx = $1 + 0
              rx = $4 + 0
              loss = 100
              for (i = 1; i <= NF; i++) {
                if ($i ~ /%$/) {
                  gsub(/%/, "", $i)
                  loss = $i + 0
                  break
                }
              }
              printf "1 %d %d %s\n", tx, rx, loss
              found = 1
            }
            END { if (!found) print "0 null null null" }
          ' "$file"
        )
        if [ "$found" != "1" ]; then
          err=$(head -n 1 "$file" 2>/dev/null | cut -c 1-160 || true)
          jq -cn \
            --argjson rc "$rc" \
            --arg err "$err" \
            '{probe_ok: false, exit_code: $rc, tx: null, rx: null, loss_pct: null, min_ms: null, avg_ms: null, max_ms: null, mdev_ms: null, rtts_ms: null, error: $err}'
          return 0
        fi
        read -r rtt_min rtt_avg rtt_max rtt_mdev < <(
          awk '
            /^(rtt|round-trip)/ {
              split($4, a, "/")
              printf "%s %s %s %s\n", a[1], a[2], a[3], a[4]
              found = 1
            }
            END { if (!found) print "null null null null" }
          ' "$file"
        )
        rtts_json=$(
          awk -v n="$count" '
            /icmp_seq=[0-9]+/ && /time=[0-9.]+/ {
              seq = ""
              t = ""
              for (i = 1; i <= NF; i++) {
                if ($i ~ /^icmp_seq=/) {
                  split($i, a, "=")
                  seq = a[2] + 0
                } else if ($i ~ /^time=/) {
                  split($i, b, "=")
                  t = b[2]
                }
              }
              if (seq >= 1 && seq <= n && t != "") rtt[seq] = t
            }
            END {
              printf "["
              for (i = 1; i <= n; i++) {
                if (i > 1) printf ","
                if (i in rtt) printf "%s", rtt[i]
                else printf "null"
              }
              printf "]"
            }
          ' "$file"
        )
        jq -cn \
          --argjson rc "$rc" \
          --argjson tx "$tx" \
          --argjson rx "$rx" \
          --argjson loss "$loss" \
          --argjson min "$rtt_min" \
          --argjson avg "$rtt_avg" \
          --argjson max "$rtt_max" \
          --argjson mdev "$rtt_mdev" \
          --argjson rtts "$rtts_json" \
          '{probe_ok: true, exit_code: $rc, tx: $tx, rx: $rx, loss_pct: $loss, min_ms: $min, avg_ms: $avg, max_ms: $max, mdev_ms: $mdev, rtts_ms: $rtts}'
      }

      probe_mtu() {
        local target="$1"
        local payload="$2"
        local file="$3"
        local rc=0
        local rtt
        ping -c 1 -W 2 -M "do" -s "$payload" "$target" >"$file" 2>&1 || rc=$?
        rtt=$(
          awk '
            /time=[0-9.]+/ {
              for (i = 1; i <= NF; i++) {
                if ($i ~ /^time=/) {
                  split($i, b, "=")
                  print b[2]
                  found = 1
                  exit
                }
              }
            }
            END { if (!found) print "null" }
          ' "$file"
        )
        jq -cn \
          --argjson ok "$([ "$rc" -eq 0 ] && echo true || echo false)" \
          --argjson payload "$payload" \
          --argjson ip_bytes "$((payload + 28))" \
          --argjson rc "$rc" \
          --argjson rtt "$rtt" \
          '{ok: $ok, payload_bytes: $payload, ip_bytes: $ip_bytes, exit_code: $rc, rtt_ms: $rtt}'
      }

      probe_tcp() {
        local target="$1"
        local port="$2"
        local expected_active="$3"
        local start end
        start=$(date +%s%3N)
        if printf 'exec 3<>"/dev/tcp/%s/%s"\n' "$target" "$port" | timeout 2 "${pkgs.bash}/bin/bash" 2>/dev/null; then
          end=$(date +%s%3N)
          jq -cn \
            --argjson port "$port" \
            --argjson ms "$((end - start))" \
            --argjson expected_active "$expected_active" \
            '{ok: true, port: $port, connect_ms: $ms, expected_active: $expected_active}'
        else
          jq -cn \
            --argjson port "$port" \
            --argjson expected_active "$expected_active" \
            '{ok: false, port: $port, connect_ms: null, expected_active: $expected_active}'
        fi
      }

      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT

      ts_now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
      peer_before=$(query_peer)

      ping -c "${probeCount}" -W 2 "${tsTarget}" >"$tmp/ts.out" 2>&1 &
      pid_ts=$!
      ping -c "${probeCount}" -W 2 "${wgTarget}" >"$tmp/wg.out" 2>&1 &
      pid_wg=$!
      rc_ts=0
      rc_wg=0
      wait "$pid_ts" || rc_ts=$?
      wait "$pid_wg" || rc_wg=$?

      peer_after=$(query_peer)
      ts_ping=$(parse_ping "$tmp/ts.out" "$rc_ts" "${probeCount}")
      wg_ping=$(parse_ping "$tmp/wg.out" "$rc_wg" "${probeCount}")

      probe_mtu "${tsTarget}" "${tsMtuPayload}" "$tmp/ts-mtu.out" >"$tmp/ts-mtu.json" &
      pid_ts_mtu=$!
      probe_mtu "${wgTarget}" "${wgMtuPayload}" "$tmp/wg-mtu.out" >"$tmp/wg-mtu.json" &
      pid_wg_mtu=$!
      probe_tcp "${tsTarget}" "${tcpPort}" "${tsExpectedActive}" >"$tmp/ts-tcp.json" &
      pid_ts_tcp=$!
      probe_tcp "${wgTarget}" "${tcpPort}" "${wgExpectedActive}" >"$tmp/wg-tcp.json" &
      pid_wg_tcp=$!
      wait "$pid_ts_mtu" "$pid_wg_mtu" "$pid_ts_tcp" "$pid_wg_tcp"

      ts_mtu=$(cat "$tmp/ts-mtu.json")
      wg_mtu=$(cat "$tmp/wg-mtu.json")
      ts_tcp=$(cat "$tmp/ts-tcp.json")
      wg_tcp=$(cat "$tmp/wg-tcp.json")

      mkdir -p "${stateDir}"
      jq -cn \
        --arg ts "$ts_now" \
        --arg active_transport "${activeTransport}" \
        --argjson ts_ping "$ts_ping" \
        --argjson wg_ping "$wg_ping" \
        --argjson ts_mtu "$ts_mtu" \
        --argjson wg_mtu "$wg_mtu" \
        --argjson ts_tcp "$ts_tcp" \
        --argjson wg_tcp "$wg_tcp" \
        --argjson peer_before "$peer_before" \
        --argjson peer_after "$peer_after" \
        '{schema: 2, ts: $ts, active_transport: $active_transport, ts_ping: $ts_ping, wg_ping: $wg_ping, ts_mtu: $ts_mtu, wg_mtu: $wg_mtu, ts_tcp: $ts_tcp, wg_tcp: $wg_tcp, peer_before: $peer_before, peer_after: $peer_after}' \
        >> "${samplesFile}"
    '';
  };
in
{
  shelken.impermanence.directories = [ stateDir ];

  systemd.services.ts-stage2-keepalive = {
    description = "对齐 WireGuard 25s 保活，维持 Tailscale 热连接路径";
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    wants = [ "network-online.target" ];
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe keepalive;
      TimeoutStartSec = "10s";
      PrivateTmp = true;
      ProtectHome = true;
    };
  };

  systemd.timers.ts-stage2-keepalive = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "25s";
      AccuracySec = "1s";
    };
  };

  systemd.services.ts-stage2-probe = {
    description = "Tailscale 与 WireGuard 双路径 RTT/MTU/TCP/直连对比采样";
    after = [
      "network-online.target"
      "tailscaled.service"
    ];
    wants = [ "network-online.target" ];
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe probe;
      StateDirectory = "ts-stage2-probe";
      TimeoutStartSec = "60s";
      PrivateTmp = true;
      ProtectHome = true;
    };
  };

  systemd.timers.ts-stage2-probe = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "5min";
      RandomizedDelaySec = "15s";
    };
  };
}
