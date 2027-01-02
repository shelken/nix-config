{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.tailscale ];

  flake.modules.darwin.tailscale.homebrew.casks = [ "tailscale-app" ];

  flake.modules.nixos.tailscale =
    {
      config,
      lib,
      options,
      mylib,
      ...
    }:
    let
      cfg = config.shelken.tailscale;
      hasAutoAuth = cfg.authTags != [ ];
      isRouter = cfg.routingFeatures == "server" || cfg.routingFeatures == "both";
    in
    {
      options.shelken.tailscale = {
        authTags = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "自动入网声明的 Tailscale tag 列表，非空时启用 OAuth Client Secret 自动登录";
        };
        acceptRoutes = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "是否接受 Tailnet 中其他节点通告的子网路由";
        };
        routingFeatures = lib.mkOption {
          type = lib.types.enum [
            "none"
            "client"
            "server"
            "both"
          ];
          default = "client";
          description = "Tailscale 路由特性模式（server/both 会开启内核 IPv4/IPv6 转发）";
        };
        advertiseRoutes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "对外通告的子网路由 CIDR 列表（仅在 routingFeatures 为 server 或 both 时生效）";
        };
        snatSubnetRoutes = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "作为子网路由器转发流量时是否启用 SNAT";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 41641;
          description = "Tailscale 隧道监听 UDP 端口";
        };
        authSecretFile = lib.mkOption {
          type = lib.types.str;
          default = "tailscale.yaml";
          description = "存放 Tailscale OAuth Client Secret 的 sops 密文文件名";
        };
        authSecretKey = lib.mkOption {
          type = lib.types.str;
          default = "tailscale/oauth-secret";
          description = "sops 密文文件中 OAuth Client Secret 对应的键名";
        };
        readyUnit = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = if hasAutoAuth then "tailscaled-autoconnect.service" else "tailscaled.service";
          description = "Tailscale 完成就绪（含自动入网）的 systemd unit 名";
        };
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = cfg.advertiseRoutes == [ ] || isRouter;
              message = "tailscale: 通告 advertiseRoutes 时 routingFeatures 必须为 server 或 both";
            }
          ];

          networking.firewall = {
            trustedInterfaces = [ "tailscale0" ];
            checkReversePath = lib.mkDefault "loose";
          };

          services.tailscale = {
            enable = true;
            useRoutingFeatures = cfg.routingFeatures;
            inherit (cfg) port;
            openFirewall = true;
            extraSetFlags = [
              (if cfg.acceptRoutes then "--accept-routes" else "--accept-routes=false")
              "--accept-dns=false"
            ]
            ++ lib.optionals isRouter [
              "--advertise-routes=${lib.concatStringsSep "," cfg.advertiseRoutes}"
              "--snat-subnet-routes=${lib.boolToString cfg.snatSubnetRoutes}"
            ];
          };

          # EXTERNAL: TOFIX: NixOS/nixpkgs#570148 未修：tailscaled-set 移出 multi-user.target 且无 RemainAfterExit 导致 extraSetFlags 变更不随 switch 生效；用 after 解除隐式 Before 避免断网开机阻塞，上游修复后移除
          systemd.services.tailscaled-set = {
            wantedBy = [ "multi-user.target" ];
            after = [ "multi-user.target" ];
            stopIfChanged = false;
            serviceConfig.RemainAfterExit = true;
          };
        }

        (lib.mkIf hasAutoAuth (
          lib.mkMerge [
            {
              assertions = [
                {
                  assertion = options ? sops;
                  message = "tailscale: 启用 authTags 自动入网时必须导入 self.modules.nixos.sops";
                }
              ];

              services.tailscale = {
                authKeyParameters = {
                  ephemeral = false;
                  preauthorized = true;
                };
                extraUpFlags = [ "--advertise-tags=${lib.concatStringsSep "," cfg.authTags}" ];
              };
            }

            (lib.optionalAttrs (options ? sops) {
              sops.secrets.${cfg.authSecretKey} = {
                sopsFile = mylib.mkSopsFile cfg.authSecretFile;
              };

              services.tailscale.authKeyFile = config.sops.secrets.${cfg.authSecretKey}.path;
            })
          ]
        ))

        {
          shelken.impermanence.directories = [ "/var/lib/tailscale" ];
        }
      ];
    };
}
