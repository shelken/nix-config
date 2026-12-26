{
  config,
  lib,
  pkgs,
  ...
}:
let
  stateDir = "/var/lib/ts-stage2-probe";
  samplesFile = "${stateDir}/samples.jsonl";
  tsTarget = "100.97.2.2";
  wgTarget = "10.99.0.2";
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
        tailscale status --json 2>/dev/null \
          | jq -c --arg host "${peerHost}" --arg ip "${tsTarget}" '
              ([.Peer[]? | select(.HostName == $host or ((.TailscaleIPs // []) | index($ip)))] | first) as $p
              | if $p == null then
                  {cur_addr: "", relay: "", active: false, online: false}
                else
                  {
                    cur_addr: ($p.CurAddr // ""),
                    relay: ($p.Relay // ""),
                    active: ($p.Active // false),
                    online: ($p.Online // false)
                  }
                end
            ' 2>/dev/null \
          || printf '{"cur_addr":"","relay":"","active":false,"online":false}'
      }

      parse_ping() {
        local file="$1"
        local tx rx loss rtt_min rtt_avg rtt_max rtt_mdev
        read -r tx rx loss < <(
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
              printf "%d %d %s\n", tx, rx, loss
              found = 1
            }
            END { if (!found) print "5 0 100" }
          ' "$file"
        )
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
          --argjson tx "$tx" \
          --argjson rx "$rx" \
          --argjson loss "$loss" \
          --argjson min "$rtt_min" \
          --argjson avg "$rtt_avg" \
          --argjson max "$rtt_max" \
          --argjson mdev "$rtt_mdev" \
          '{tx: $tx, rx: $rx, loss_pct: $loss, min_ms: $min, avg_ms: $avg, max_ms: $max, mdev_ms: $mdev}'
      }

      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT

      ts_now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
      peer_before=$(query_peer)

      ping -c 5 -W 2 "${tsTarget}" >"$tmp/ts.out" 2>&1 &
      pid_ts=$!
      ping -c 5 -W 2 "${wgTarget}" >"$tmp/wg.out" 2>&1 &
      pid_wg=$!
      wait "$pid_ts" || true
      wait "$pid_wg" || true

      peer_after=$(query_peer)
      ts_ping=$(parse_ping "$tmp/ts.out")
      wg_ping=$(parse_ping "$tmp/wg.out")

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
