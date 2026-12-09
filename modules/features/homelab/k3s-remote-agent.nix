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
      ...
    }:
    let
      cfg = config.shelken.k3sRemoteAgent;
      yaml = pkgs.formats.yaml { };
      # renovate: datasource=github-releases depName=k3s-io/k3s
      k3sMinor = "1.37";
      vpsSecrets = mylib.mkSopsFile "vps.yaml";

      k3sConfig = {
        kubelet-arg = [
          "image-gc-low-threshold=75"
          "image-gc-high-threshold=80"
          "feature-gates=ImageVolume=true"
          "system-reserved=memory=1024Mi"
          "eviction-hard=memory.available<500Mi,nodefs.available<5%,imagefs.available<5%"
        ];
        node-ip = cfg.nodeIP;
        node-label = cfg.nodeLabels;
        node-taint = cfg.nodeTaints;
      };
    in
    {
      options.shelken.k3sRemoteAgent = {
        wgAddress = lib.mkOption {
          type = lib.types.str;
          default = "10.99.0.2/30";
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
          default = "10.99.0.2";
          description = "节点向控制面通告的 InternalIP（取 WG 地址）";
        };
        serverAddr = lib.mkOption {
          type = lib.types.str;
          default = "https://${myvars.networking.hostAddress."sakamoto-k8s".address}:6443";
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
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = !config.zramSwap.enable && config.swapDevices == [ ];
              message = "k3s-remote-agent: kubelet 默认拒绝在开启 swap 时启动，不得启用 zramSwap 或 swapDevices";
            }
            {
              assertion = options ? sops;
              message = "k3s-remote-agent: 必须导入 self.modules.nixos.sops 以解密 WireGuard 密钥与 k3s-token";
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

          zramSwap.enable = lib.mkForce false;

          boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkDefault 1;

          networking.firewall = {
            checkReversePath = lib.mkDefault "loose";
            trustedInterfaces = [
              "wg0"
              "cilium_host"
              "cilium_net"
              "lxc+"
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
            package = pkgs."k3s_${lib.replaceStrings [ "." ] [ "_" ] k3sMinor}";
            inherit (cfg) serverAddr;
            configPath = yaml.generate "k3s-remote-agent-config.yaml" k3sConfig;
          };

          systemd.services.k3s = {
            after = [ "wg-quick-wg0.service" ];
            wants = [ "wg-quick-wg0.service" ];
          };
        }

        (lib.optionalAttrs (options ? sops) {
          sops.secrets = {
            k3s-token = {
              sopsFile = mylib.mkSopsFile "k8s.yaml";
            };
            "wireguard/remote-private-key" = {
              sopsFile = vpsSecrets;
            };
            "wireguard/router-public-key" = {
              sopsFile = vpsSecrets;
            };
          };

          sops.templates."wg0.conf" = {
            content = ''
              [Interface]
              Address = ${cfg.wgAddress}
              ListenPort = ${toString cfg.wgListenPort}
              MTU = ${toString cfg.wgMtu}
              PrivateKey = ${config.sops.placeholder."wireguard/remote-private-key"}

              [Peer]
              PublicKey = ${config.sops.placeholder."wireguard/router-public-key"}
              AllowedIPs = 10.99.0.1/32, 192.168.6.0/24, 192.168.69.0/24, 10.42.0.0/16
            '';
            restartUnits = [ "wg-quick-wg0.service" ];
          };

          networking.wg-quick.interfaces.wg0.configFile = config.sops.templates."wg0.conf".path;

          services.k3s.tokenFile = config.sops.secrets.k3s-token.path;
        })
      ];
    };
}
