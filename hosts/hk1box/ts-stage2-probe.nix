{
  config,
  lib,
  myvars,
  pkgs,
  ...
}:
let
  stateDir = "/var/lib/ts-stage2-probe";
  samplesFile = "${stateDir}/samples.jsonl";
  tsTarget = "100.97.2.2";
  wgTarget = myvars.networking.remoteWireguard.remoteIP;
  peerHost = "vps-oc-arm";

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
        local found tx rx loss rtt_min rtt_avg rtt_max rtt_mdev err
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
            '{probe_ok: false, exit_code: $rc, tx: null, rx: null, loss_pct: null, min_ms: null, avg_ms: null, max_ms: null, mdev_ms: null, error: $err}'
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
        jq -cn \
          --argjson rc "$rc" \
          --argjson tx "$tx" \
          --argjson rx "$rx" \
          --argjson loss "$loss" \
          --argjson min "$rtt_min" \
          --argjson avg "$rtt_avg" \
          --argjson max "$rtt_max" \
          --argjson mdev "$rtt_mdev" \
          '{probe_ok: true, exit_code: $rc, tx: $tx, rx: $rx, loss_pct: $loss, min_ms: $min, avg_ms: $avg, max_ms: $max, mdev_ms: $mdev}'
      }

      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT

      ts_now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
      peer_before=$(query_peer)

      ping -c 5 -W 2 "${tsTarget}" >"$tmp/ts.out" 2>&1 &
      pid_ts=$!
      ping -c 5 -W 2 "${wgTarget}" >"$tmp/wg.out" 2>&1 &
      pid_wg=$!
      rc_ts=0
      rc_wg=0
      wait "$pid_ts" || rc_ts=$?
      wait "$pid_wg" || rc_wg=$?

      peer_after=$(query_peer)
      ts_ping=$(parse_ping "$tmp/ts.out" "$rc_ts")
      wg_ping=$(parse_ping "$tmp/wg.out" "$rc_wg")

      mkdir -p "${stateDir}"
      jq -cn \
        --arg ts "$ts_now" \
        --argjson ts_ping "$ts_ping" \
        --argjson wg_ping "$wg_ping" \
        --argjson peer_before "$peer_before" \
        --argjson peer_after "$peer_after" \
        '{ts: $ts, ts_ping: $ts_ping, wg_ping: $wg_ping, peer_before: $peer_before, peer_after: $peer_after}' \
        >> "${samplesFile}"
    '';
  };
in
{
  shelken.impermanence.directories = [ stateDir ];

  systemd.services.ts-stage2-probe = {
    description = "阶段二 Tailscale 与 WireGuard 路径 RTT/直连采样";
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
      TimeoutStartSec = "45s";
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
