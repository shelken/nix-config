{ config, ... }:
{
  flake.modules.nixos.k8s.imports = [ config.flake.modules.nixos.k3s-node ];

  flake.modules.nixos.k3s-node =
    {
      config,
      lib,
      options,
      pkgs,
      myvars,
      mylib,
      ...
    }:
    let
      cluster = myvars.networking.k3sCluster;
      hostName = config.networking.hostName;
      cfg = config.shelken.k3s;
      isServer = cfg.role == "server";
      isBootstrap = isServer && hostName == cluster.bootstrap;
      isEtcdSnapshotNode = isServer && hostName == cluster.etcdSnapshotNode;
      clusterServerCount = builtins.length cluster.servers;
      derivedApiVipPeers = map (n: myvars.networking.hostAddress.${n}.address) (
        builtins.filter (n: n != hostName) cluster.servers
      );
      yaml = pkgs.formats.yaml { };
      k3sCommon = import ./_common.nix { inherit lib; };

      kubeletArgs = k3sCommon.mkKubeletArgs {
        imageGCLow = cfg.imageGC.low;
        imageGCHigh = cfg.imageGC.high;
        extraArgs = [
          "allowed-unsafe-sysctls=net.ipv6.*"
        ]
        ++ lib.optional (
          isServer && cfg.systemReservedMemory != null
        ) "system-reserved=memory=${cfg.systemReservedMemory}";
      };

      controllerArgs = [
        "bind-address=0.0.0.0"
        "feature-gates=ImageVolume=true"
        "leader-elect-lease-duration=60s"
        "leader-elect-renew-deadline=40s"
        "leader-elect-retry-period=10s"
      ];

      commonConfig = {
        kubelet-arg = kubeletArgs;
        node-ip = cfg.nodeIP;
        node-label = cfg.nodeLabels;
        private-registry = "${./registries.yaml}";
      };

      checkK3sReadyz = pkgs.writeShellScript "check-k3s-readyz" ''
        exec ${pkgs.curl}/bin/curl --silent --fail --max-time 2 \
          --cacert /var/lib/rancher/k3s/server/tls/server-ca.crt \
          --cert /var/lib/rancher/k3s/server/tls/client-admin.crt \
          --key /var/lib/rancher/k3s/server/tls/client-admin.key \
          https://127.0.0.1:6444/readyz >/dev/null
      '';

      serverConfig = {
        cluster-cidr = myvars.networking.cidrs.k8sPod;
        disable = [
          "flannel"
          "local-storage"
          "servicelb"
          "traefik"
          "gateway-api-crd"
          "coredns"
          "metrics-server"
        ];
        disable-cloud-controller = true;
        disable-kube-proxy = true;
        disable-network-policy = true;
        docker = false;
        embedded-registry = false;
        etcd-arg = [
          "election-timeout=5000"
          "heartbeat-interval=500"
          # 必须是纳秒整数：k3s 经 yaml 写 etcd 配置，写成 1s 会反序列化失败
          "warning-apply-duration=1000000000"
          "warning-unary-request-duration=1000000000"
        ];
        etcd-expose-metrics = true;
        etcd-snapshot-compress = true;
        etcd-snapshot-retention = 14;
        etcd-snapshot-schedule-cron = "0 */6 * * *";
        flannel-backend = "none";
        kube-apiserver-arg = [
          "--feature-gates=ImageVolume=true,MutatingAdmissionPolicy=true,ResourceHealthStatus=true"
          "--runtime-config=admissionregistration.k8s.io/v1beta1=true"
          "--audit-policy-file=${./audit-policy.yaml}"
          "--audit-log-path=/var/lib/rancher/k3s/server/logs/audit.log"
          "--audit-log-maxage=14"
          "--audit-log-maxbackup=20"
          "--audit-log-maxsize=50"
        ];
        kube-controller-manager-arg = controllerArgs;
        kube-scheduler-arg = controllerArgs;
        # 控制面恢复的 etcd 里 Secret 已加密，缺了这项就读不出来
        secrets-encryption = true;
        service-cidr = myvars.networking.cidrs.k8sService;
        tls-san = [
          cfg.nodeIP
          myvars.networking.k8sApiVip
          "k8s-vip.lan"
          "k8s-vip"
          "k8s-vip.ooooo.space"
        ];
        write-kubeconfig-mode = "0600";
      }
      // lib.optionalAttrs isBootstrap {
        cluster-init = true;
      }
      // lib.optionalAttrs isEtcdSnapshotNode {
        etcd-s3 = true;
        etcd-s3-bucket = "k3s-etcd";
        etcd-s3-bucket-lookup-type = "path";
        etcd-s3-endpoint = "rustfs.int.ooooo.space";
        etcd-s3-retention = 14;
      };
    in
    {
      options.shelken.k3s = {
        role = lib.mkOption {
          type = lib.types.enum [
            "server"
            "agent"
          ];
          default = if builtins.elem hostName cluster.servers then "server" else "agent";
          description = "控制面（server）或 worker（agent）";
        };
        # 节点根分区只放系统与镜像，Longhorn 不在根分区上；阈值太低时 nix store 稍涨就会触发 GC 失败告警
        imageGC = {
          low = lib.mkOption {
            type = lib.types.ints.between 0 100;
            default = 75;
          };
          high = lib.mkOption {
            type = lib.types.ints.between 0 100;
            default = 80;
          };
        };
        nodeLabels = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "节点注册时带上的标签";
        };
        nodeTaints = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "节点注册时带上的污点";
        };
        nodeIP = lib.mkOption {
          type = lib.types.str;
          default = myvars.networking.hostAddress.${config.networking.hostName}.address;
          description = "节点通告的地址，默认取 vars/networking.nix 里同名主机的地址";
        };
        dataMounts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "k3s 启动前必须已挂载的路径，用于数据盘缺席时不启动 k3s";
        };
        apiVipInterface = lib.mkOption {
          type = lib.types.str;
          default = "eth1";
          description = "keepalived 绑定 API VIP 的网络接口";
        };
        apiVipPeers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = derivedApiVipPeers;
          description = "keepalived VRRP 单播对端节点 IP 列表（不包含本机）";
        };
        systemReservedMemory = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "server 角色传递给 kubelet 的 system-reserved 内存预留值";
        };
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = cfg.imageGC.low < cfg.imageGC.high;
              message = "k3s-node: 镜像回收目标必须低于触发阈值";
            }
            {
              assertion =
                !(builtins.elem "node.longhorn.io/create-default-disk=true" cfg.nodeLabels)
                || cfg.dataMounts != [ ];
              message = "k3s-node: 声明 Longhorn 默认盘标签时必须配置 dataMounts，避免数据盘缺席仍启动 k3s";
            }
            {
              assertion = !(builtins.elem cfg.nodeIP cfg.apiVipPeers);
              message = "k3s-node: apiVipPeers 不得包含本机 nodeIP";
            }
            {
              assertion = clusterServerCount == 1 || clusterServerCount == 3;
              message = "k3s-node: k3sCluster.servers 只能包含 1 或 3 个节点";
            }
            {
              assertion = builtins.length (lib.unique cluster.servers) == clusterServerCount;
              message = "k3s-node: k3sCluster.servers 不得包含重复节点";
            }
            {
              assertion = builtins.all (n: myvars.networking.hostAddress ? ${n}) cluster.servers;
              message = "k3s-node: k3sCluster.servers 中的节点必须全部存在于 hostAddress";
            }
            {
              assertion = builtins.elem cluster.bootstrap cluster.servers;
              message = "k3s-node: k3sCluster.bootstrap 必须属于 k3sCluster.servers";
            }
            {
              assertion = builtins.elem cluster.etcdSnapshotNode cluster.servers;
              message = "k3s-node: k3sCluster.etcdSnapshotNode 必须属于 k3sCluster.servers";
            }
            {
              assertion = cluster.etcdSnapshotNode == "sakamoto-k8s";
              message = "k3s-node: etcd-s3 凭证目前仅存在于 hosts/sakamoto-k8s.yaml，迁移至共享 sops/secrets/k8s.yaml 前 etcdSnapshotNode 必须为 sakamoto-k8s";
            }
          ]
          ++ k3sCommon.mkCommonAssertions {
            prefix = "k3s-node";
            inherit config options;
            sopsMessage = "必须导入 self.modules.nixos.sops（控制面解密 etcd-s3 凭证，agent 解密 k3s-token）";
          };

          services.k3s = {
            enable = true;
            # 写死 minor：升级 minor 必须有意为之，先 server 后 agent
            package = k3sCommon.mkPackage pkgs;
            inherit (cfg) role;
            nodeTaint = cfg.nodeTaints;
            gracefulNodeShutdown = {
              enable = true;
              shutdownGracePeriod = "60s";
              shutdownGracePeriodCriticalPods = "20s";
            };
            configPath = yaml.generate "k3s-config.yaml" (
              commonConfig // lib.optionalAttrs isServer serverConfig
            );
          };

          services.logind.settings.Login.InhibitDelayMaxSec = "70s";

          services.openiscsi = {
            enable = true;
            name = "iqn.2026-11.lan.home:${config.networking.hostName}";
          };
          boot.supportedFilesystems.nfs = true;
          environment.systemPackages = with pkgs; [
            nfs-utils
            cryptsetup
            e2fsprogs
            openiscsi
          ];
          # Longhorn 的容器 nsenter 进宿主后沿用容器自己的 PATH，找不到 NixOS 的命令
          systemd.tmpfiles.rules = [ "L+ /usr/local/bin - - - - /run/current-system/sw/bin" ];
          systemd.services.k3s = {
            after = [ "iscsid.service" ];
            wants = [ "iscsid.service" ];
            unitConfig = lib.optionalAttrs (cfg.dataMounts != [ ]) {
              RequiresMountsFor = cfg.dataMounts;
            };
          };

          boot.kernelModules = [
            "iscsi_tcp"
            "dm_crypt"
            "cifs"
            "nls_utf8" # cifs 的 iocharset=utf8 依赖
          ];

          networking.firewall.enable = false;

          # Lima 节点随宿主 macOS 睡眠暂停，恢复后时钟会瞬间偏差很大，必须允许任意次步进校时
          services.chrony = {
            enable = true;
            extraConfig = "makestep 1 -1";
          };
        }

        (lib.mkIf isEtcdSnapshotNode (
          lib.optionalAttrs (options ? sops) {
            sops.secrets = lib.genAttrs [
              "etcd-s3/access-key"
              "etcd-s3/secret-key"
            ] (_: { });

            sops.templates."k3s-etcd-s3.env" = {
              content = ''
                AWS_ACCESS_KEY_ID=${config.sops.placeholder."etcd-s3/access-key"}
                AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."etcd-s3/secret-key"}
              '';
              restartUnits = [ "k3s.service" ];
            };

            services.k3s.environmentFile = config.sops.templates."k3s-etcd-s3.env".path;
          }
        ))

        (lib.mkIf isServer {
          services.keepalived = {
            enable = true;
            enableScriptSecurity = true;
            vrrpScripts.k3s-readyz = {
              script = "${checkK3sReadyz}";
              interval = 2;
              timeout = 3;
              fall = 3;
              rise = 2;
              weight = -20;
              user = "root";
              group = "root";
            };
            vrrpInstances.k3s-api = {
              interface = cfg.apiVipInterface;
              state = "BACKUP";
              virtualRouterId = 69;
              priority = 100;
              unicastSrcIp = if cfg.apiVipPeers != [ ] then cfg.nodeIP else null;
              unicastPeers = cfg.apiVipPeers;
              virtualIps = [
                {
                  addr = "${myvars.networking.k8sApiVip}/${toString myvars.networking.prefixLength}";
                }
              ];
              trackScripts = [ "k3s-readyz" ];
            };
          };

          systemd.services.keepalived = {
            after = [ "network-online.target" ];
            wants = [ "network-online.target" ];
          };
        })

        (lib.mkIf (!isBootstrap) (
          lib.optionalAttrs (options ? sops) {
            services.k3s = {
              serverAddr = k3sCommon.defaultServerAddr myvars;
              tokenFile = config.sops.secrets.k3s-token.path;
            };

            sops.secrets.k3s-token = k3sCommon.mkAgentTokenSecret mylib;
          }
        ))

        {
          shelken.impermanence.directories = k3sCommon.persistDirectories ++ [ "/var/lib/iscsi" ];
        }
      ];
    };
}
