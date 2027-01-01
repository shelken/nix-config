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
      yaml = pkgs.formats.yaml { };
      k3sCommon = import ./k3s-node/_common.nix { inherit lib; };
      vpsSecrets = mylib.mkSopsFile "vps.yaml";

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
        wgAddress = lib.mkOption {
          type = lib.types.str;
          default = "${myvars.networking.remoteWireguard.remoteIP}/${toString myvars.networking.remoteWireguard.prefixLength}";
          description = "跨站 WireGuard 隧道接口地址（CIDR）";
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
          default = builtins.head (lib.splitString "/" cfg.wgAddress);
          description = "节点向控制面通告的 InternalIP（默认从 wgAddress 推导）";
        };
        serverAddr = lib.mkOption {
          type = lib.types.str;
          default = k3sCommon.defaultServerAddr myvars;
          description = "主集群 k3s 控制面地址（经 WG 隧道访问）";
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
          default = "wireguard-wg0.service";
          description = "跨站 WireGuard 隧道对应的 systemd unit 名";
        };
        gracefulShutdown = k3sCommon.mkShutdownOptions;
      };

      config = lib.mkMerge [
        (k3sCommon.mkShutdownConfig {
          inherit pkgs;
          inherit (cfg.gracefulShutdown)
            gracePeriodSec
            criticalPodsGracePeriodSec
            inhibitDelayMaxSec
            stopPodsGraceSec
            ;
          extraAfter = [ cfg.tunnelUnit ];
        })

        {
          assertions =
            k3sCommon.mkCommonAssertions {
              prefix = "k3s-remote-agent";
              inherit config options;
              shutdown = cfg.gracefulShutdown;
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
                message = "k3s-remote-agent: 不得与 Tailscale --accept-routes 共存，否则 table 52 会抢占 WireGuard 的家庭网段路由";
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
            configPath = yaml.generate "k3s-remote-agent-config.yaml" k3sConfig;
          };

          systemd.services.k3s = {
            after = [ cfg.tunnelUnit ];
            wants = [ cfg.tunnelUnit ];
          };
        }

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
              restartUnits = [ cfg.tunnelUnit ];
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
                  myvars.networking.cidrs.lan
                  myvars.networking.cidrs.k8sLb
                  myvars.networking.cidrs.k8sPod
                ];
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
