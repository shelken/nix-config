{ lib }:
let
  # renovate: datasource=github-releases depName=k3s-io/k3s
  k3sMinor = "1.37";
in
{
  mkPackage = pkgs: pkgs."k3s_${lib.replaceStrings [ "." ] [ "_" ] k3sMinor}";

  mkKubeletArgs =
    {
      imageGCLow ? 75,
      imageGCHigh ? 80,
      extraArgs ? [ ],
    }:
    [
      "image-gc-low-threshold=${toString imageGCLow}"
      "image-gc-high-threshold=${toString imageGCHigh}"
      "feature-gates=ImageVolume=true"
    ]
    ++ extraArgs
    ++ [ "eviction-hard=memory.available<500Mi,nodefs.available<5%,imagefs.available<5%" ];

  mkShutdownOptions = {
    gracePeriodSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
      description = "节点关机时 kubelet 终止全部 Pod（含普通与关键 Pod）的总宽限期（秒）";
    };
    criticalPodsGracePeriodSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 20;
      description = "总宽限期末尾专用于终止关键系统 Pod 的时长（秒），须小于 gracePeriodSec";
    };
    inhibitDelayMaxSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 65;
      description = "systemd-logind 允许延迟关机锁持有的最大时长（秒），须不小于 gracePeriodSec";
    };
    stopPodsGraceSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 15;
      description = "k3s 停止后、网络断开前兜底清理残留容器时等待 SIGTERM 的时长（秒）";
    };
  };

  mkCommonAssertions =
    {
      prefix,
      config,
      options,
      shutdown,
      sopsMessage,
    }:
    [
      {
        assertion = !config.zramSwap.enable && config.swapDevices == [ ];
        message = "${prefix}: kubelet 默认拒绝在开启 swap 时启动，不得启用 zramSwap 或 swapDevices";
      }
      {
        assertion = options ? sops;
        message = "${prefix}: ${sopsMessage}";
      }
      {
        assertion = shutdown.criticalPodsGracePeriodSec < shutdown.gracePeriodSec;
        message = "${prefix}: gracefulShutdown.criticalPodsGracePeriodSec 必须小于 gracePeriodSec，为普通 Pod 留出排空窗口";
      }
      {
        assertion = shutdown.inhibitDelayMaxSec >= shutdown.gracePeriodSec;
        message = "${prefix}: gracefulShutdown.inhibitDelayMaxSec 必须不小于 gracePeriodSec，否则 logind 会提前放行关机并终止 k3s";
      }
    ];

  mkShutdownConfig =
    {
      pkgs,
      gracePeriodSec,
      criticalPodsGracePeriodSec,
      inhibitDelayMaxSec,
      stopPodsGraceSec,
      extraAfter,
    }:
    let
      stopPodsScript = pkgs.writeShellScript "k3s-stop-pods" ''
        set -eu
        PATH=${
          lib.makeBinPath [
            pkgs.coreutils
            pkgs.findutils
          ]
        }
        cg=/sys/fs/cgroup/kubepods.slice
        [ -d "$cg" ] || exit 0

        list_pids() {
          find "$cg" -name cgroup.procs -exec cat {} + 2>/dev/null || true
        }

        pids="$(list_pids)"
        [ -n "$pids" ] || exit 0

        for pid in $pids; do
          kill -TERM "$pid" 2>/dev/null || true
        done

        ticks=$(( ${toString stopPodsGraceSec} * 5 ))
        i=0
        while [ "$i" -lt "$ticks" ]; do
          [ -n "$(list_pids)" ] || exit 0
          sleep 0.2
          i=$(( i + 1 ))
        done

        if [ -w "$cg/cgroup.kill" ]; then
          printf '1' > "$cg/cgroup.kill" 2>/dev/null || true
        else
          for pid in $(list_pids); do
            kill -KILL "$pid" 2>/dev/null || true
          done
        fi

        while [ -n "$(list_pids)" ]; do
          sleep 0.2
        done
      '';
    in
    {
      services.k3s.gracefulNodeShutdown = {
        enable = true;
        shutdownGracePeriod = "${toString gracePeriodSec}s";
        shutdownGracePeriodCriticalPods = "${toString criticalPodsGracePeriodSec}s";
      };

      services.logind.settings.Login.InhibitDelayMaxSec = "${toString inhibitDelayMaxSec}s";

      systemd.services.k3s-stop-pods = {
        description = "Drain remaining K3s pod cgroups before network teardown";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network.target"
          "network-online.target"
          "remote-fs.target"
        ]
        ++ extraAfter;
        before = [ "k3s.service" ];
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/true";
          ExecStop = stopPodsScript;
          TimeoutStopSec = "${toString (stopPodsGraceSec + 20)}s";
        };
      };

      systemd.services.k3s.after = [ "k3s-stop-pods.service" ];
    };

  defaultServerAddr = myvars: "https://${myvars.networking.hostAddress."sakamoto-k8s".address}:6443";

  mkAgentTokenSecret = mylib: {
    sopsFile = mylib.mkSopsFile "k8s.yaml";
  };

  persistDirectories = [
    "/etc/rancher/node"
    "/var/lib/rancher/k3s"
    "/var/lib/kubelet"
    "/var/lib/cni"
    "/opt/cni/bin"
    "/var/lib/fluent-bit"
    "/var/mnt/local-hostpath"
    "/data/envoy-geoip"
  ];
}
