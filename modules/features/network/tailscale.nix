{ ... }:
{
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
      };

      config = lib.mkMerge [
        {
          networking.firewall = {
            trustedInterfaces = [ "tailscale0" ];
            checkReversePath = "loose";
          };

          services.tailscale = {
            enable = true;
            useRoutingFeatures = "client";
            openFirewall = true;
            extraSetFlags = [
              (if cfg.acceptRoutes then "--accept-routes" else "--accept-routes=false")
              "--accept-dns=false"
            ];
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
      ];
    };
}
