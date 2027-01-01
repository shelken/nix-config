{ ... }:
{
  flake.modules.nixos.k3s-remote-agent =
    {
      config,
      lib,
      options,
      pkgs,
      myvars,
      mylib,
      secretVars,
      ...
    }:
    let
      cfg = config.shelken.k3sRemoteAgent;
      isTs = cfg.transport == "ts";
      yaml = pkgs.formats.yaml { };
      k3sCommon = import ./k3s-node/_common.nix { inherit lib; };
      vpsSecrets = mylib.mkSopsFile "vps.yaml";
      homeRoutes = [
        myvars.networking.cidrs.lan
        myvars.networking.cidrs.k8sLb
        myvars.networking.cidrs.k8sPod
      ];
      tsRoutesScript = pkgs.writeShellApplication {
        name = "k3s-remote-ts-routes";
        runtimeInputs = [ pkgs.iproute2 ];
        text = ''
          action="$1"
          for cidr in ${lib.concatStringsSep " " homeRoutes}; do
            if [ "$action" = "up" ]; then
              ip route replace "$cidr" dev tailscale0
            else
              ip route del "$cidr" dev tailscale0 2>/dev/null || true
            fi
          done
        '';
      };

      k3sConfig = {
        kubelet-arg = k3sCommon.mkKubeletArgs {
          extraArgs = [ "system-reserved=memory=1024Mi" ];
        };
        node-ip = cfg.nodeIP;
        node-label = cfg.nodeLabels;
        node-taint = cfg.nodeTaints;
      };
    in
    {
      options.shelken.k3sRemoteAgent = {
        transport = lib.mkOption {
          type = lib.types.enum [
            "wg"
            "ts"
          ];
          default = myvars.networking.remoteTransport;
          description = "远程节点承载 k3s 数据面的活跃链路（wg 或 ts），另一条保持常驻待命";
        };
        wgAddress = lib.mkOption {
          type = lib.types.str;
          default = "${myvars.networking.remoteWireguard.remoteIP}/${toString myvars.networking.remoteWireguard.prefixLength}";
          description = "跨站 WireGuard 隧道接口地址（CIDR）";
        };
        tsAddress = lib.mkOption {
          type = lib.types.str;
          default = myvars.networking.remoteTailscale.remoteIP;
          description = "跨站 Tailscale 接口地址（IPv4）";
        };
        remotePodCidr = lib.mkOption {
          type = lib.types.str;
          default = "10.42.2.0/24";
          description = "远程节点的 PodCIDR，供 TS 模式经 Tailscale 子网路由放行";
        };
        wgListenPort = lib.mkOption {
          type = lib.types.port;
          default = myvars.networking.remoteWireguardPort;
          description = "跨站 WireGuard 监听 UDP 端口";
        };
        wgMtu = lib.mkOption {
          type = lib.types.int;
          default = 1420;
          description = "跨站 WireGuard MTU，需与集群 Cilium mtu 对齐";
        };
        nodeIP = lib.mkOption {
          type = lib.types.str;
          default = if isTs then cfg.tsAddress else builtins.head (lib.splitString "/" cfg.wgAddress);
          description = "节点向控制面通告的 InternalIP（按 transport 自动推导）";
        };
        serverAddr = lib.mkOption {
          type = lib.types.str;
          default = k3sCommon.defaultServerAddr myvars;
          description = "主集群 k3s 控制面地址（经活跃跨站隧道访问）";
        };
        nodeLabels = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "node-type=remote" ];
          description = "节点注册标签，用于 Cilium bgp-remote 与远程工作负载调度";
        };
        nodeTaints = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "node-type=remote:NoSchedule" ];
          description = "节点污点，默认隔离家庭普通负载与存储插件";
        };
        tunnelUnit = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = if isTs then config.shelken.tailscale.readyUnit else "wireguard-wg0.service";
          description = "当前活跃跨站隧道对应的 systemd unit 名";
        };
      };

      config = lib.mkMerge [
        {
          assertions =
            k3sCommon.mkCommonAssertions {
              prefix = "k3s-remote-agent";
              inherit config options;
              sopsMessage = "必须导入 self.modules.nixos.sops 以解密 WireGuard 密钥与 k3s-token";
            }
            ++ [
              {
                assertion =
                  config.networking.nftables.enable
                  && !config.networking.nftables.flushRuleset
                  && (!config.networking.firewall.enable || config.networking.firewall.backend == "nftables");
                message = "k3s-remote-agent: 必须启用 nftables 防火墙后端且关闭 flushRuleset（lxc* 通配符、wg-tailscale-guard 表与 Cilium/Tailscale 动态表依赖此配置）";
              }
              {
                assertion =
                  !(
                    config.services.tailscale.enable
                    && builtins.elem "--accept-routes" config.services.tailscale.extraSetFlags
                  );
                message = "k3s-remote-agent: 不得与 Tailscale --accept-routes 共存，否则 table 52 会抢占跨站路由";
              }
              {
                assertion = !isTs || config.services.tailscale.enable;
                message = "k3s-remote-agent: transport = \"ts\" 时必须启用 Tailscale";
              }
            ];

          boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkDefault 1;

          networking.firewall = {
            checkReversePath = lib.mkDefault "loose";
            trustedInterfaces = [
              "wg0"
              "cilium_host"
              "cilium_net"
              "lxc*"
            ];
            allowedTCPPorts = [
              80
              443
            ];
            allowedUDPPorts = [
              443
              cfg.wgListenPort
            ];
          };

          services.k3s = {
            enable = true;
            role = "agent";
            package = k3sCommon.mkPackage pkgs;
            inherit (cfg) serverAddr;
            gracefulNodeShutdown = {
              enable = true;
              shutdownGracePeriod = "60s";
              shutdownGracePeriodCriticalPods = "20s";
            };
            configPath = yaml.generate "k3s-remote-agent-config.yaml" k3sConfig;
          };

          services.logind.settings.Login.InhibitDelayMaxSec = "70s";

          systemd.services.k3s = {
            after = [ cfg.tunnelUnit ] ++ lib.optional isTs "k3s-remote-ts-routes.service";
            wants = [ cfg.tunnelUnit ] ++ lib.optional isTs "k3s-remote-ts-routes.service";
          };
        }

        (lib.mkIf isTs {
          shelken.tailscale = {
            routingFeatures = "server";
            advertiseRoutes = [ cfg.remotePodCidr ];
            snatSubnetRoutes = false;
          };

          systemd.services.k3s-remote-ts-routes = {
            description = "TS 模式下将家庭网段与集群 CIDR 显式路由至 tailscale0";
            after = [ cfg.tunnelUnit ];
            wants = [ cfg.tunnelUnit ];
            before = [ "k3s.service" ];
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${lib.getExe tsRoutesScript} up";
              ExecStop = "${lib.getExe tsRoutesScript} down";
            };
          };
        })

        (lib.mkIf config.services.tailscale.enable (
          let
            tsPort = toString config.services.tailscale.port;
          in
          {
            networking.nftables.tables.wg-tailscale-guard = {
              family = "inet";
              content = ''
                chain prerouting {
                  type filter hook prerouting priority raw; policy accept;
                  iifname "wg0" udp dport ${tsPort} counter drop
                }
                chain output {
                  type filter hook output priority raw; policy accept;
                  oifname "wg0" udp sport ${tsPort} counter drop
                }
              '';
            };
          }
        ))

        (lib.optionalAttrs (options ? sops) {
          sops.secrets = {
            k3s-token = k3sCommon.mkAgentTokenSecret mylib;
            "wireguard/remote-private-key" = {
              sopsFile = vpsSecrets;
              restartUnits = [ "wireguard-wg0.service" ];
            };
          };

          networking.wireguard.interfaces.wg0 = {
            ips = [ cfg.wgAddress ];
            listenPort = cfg.wgListenPort;
            mtu = cfg.wgMtu;
            privateKeyFile = config.sops.secrets."wireguard/remote-private-key".path;
            peers = [
              {
                publicKey = secretVars.routerWireguardPublicKey;
                allowedIPs = [
                  "${myvars.networking.remoteWireguard.routerIP}/32"
                ]
                ++ lib.optionals (!isTs) homeRoutes;
              }
            ];
          };

          services.k3s.tokenFile = config.sops.secrets.k3s-token.path;
        })

        {
          shelken.impermanence.directories = k3sCommon.persistDirectories;
        }
      ];
    };
}
