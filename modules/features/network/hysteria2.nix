{ config, ... }:
{
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.hysteria2 ];

  flake.modules.nixos.hysteria2 =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.hysteria2;
    in
    {
      options.shelken.hysteria2 = {
        port = lib.mkOption {
          type = lib.types.port;
          default = 10357;
          description = "Hysteria2 监听的 UDP 端口";
        };
        bandwidth = {
          up = lib.mkOption {
            type = lib.types.str;
            default = "100 mbps";
            description = "服务端上行带宽上限";
          };
          down = lib.mkOption {
            type = lib.types.str;
            default = "100 mbps";
            description = "服务端下行带宽上限";
          };
        };
        masquerade = {
          statusCode = lib.mkOption {
            type = lib.types.int;
            default = 403;
            description = "伪装响应的 HTTP 状态码";
          };
          contentType = lib.mkOption {
            type = lib.types.str;
            default = "text/plain; charset=utf-8";
            description = "伪装响应的 Content-Type 头";
          };
          content = lib.mkOption {
            type = lib.types.str;
            default = "Forbidden";
            description = "伪装响应正文";
          };
        };
      };

      config = {
        assertions = [
          {
            assertion = options ? sops;
            message = "hysteria2: 必须导入 self.modules.nixos.sops 以解密密码与 TLS 证书";
          }
        ];

        networking.firewall.allowedUDPPorts = [ cfg.port ];
      }
      // lib.optionalAttrs (options ? sops) {
        sops.secrets = {
          "hysteria2/obfs-password" = { };
          "hysteria2/auth-password" = { };
          "hysteria2/tls-cert" = {
            restartUnits = [ "hysteria2.service" ];
          };
          "hysteria2/tls-key" = {
            restartUnits = [ "hysteria2.service" ];
          };
        };

        sops.templates."hysteria2-config.yaml" = {
          content = ''
            listen: :${toString cfg.port}

            tls:
              cert: /run/credentials/hysteria2.service/tls-cert
              key: /run/credentials/hysteria2.service/tls-key

            obfs:
              type: salamander
              salamander:
                password: ${config.sops.placeholder."hysteria2/obfs-password"}

            auth:
              type: password
              password: ${config.sops.placeholder."hysteria2/auth-password"}

            bandwidth:
              up: ${cfg.bandwidth.up}
              down: ${cfg.bandwidth.down}

            masquerade:
              type: string
              string:
                content: ${builtins.toJSON cfg.masquerade.content}
                headers:
                  content-type: ${builtins.toJSON cfg.masquerade.contentType}
                statusCode: ${toString cfg.masquerade.statusCode}
          '';
          restartUnits = [ "hysteria2.service" ];
        };

        systemd.services.hysteria2 = {
          description = "Hysteria2 server";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            DynamicUser = true;
            LoadCredential = [
              "config:${config.sops.templates."hysteria2-config.yaml".path}"
              "tls-cert:${config.sops.secrets."hysteria2/tls-cert".path}"
              "tls-key:${config.sops.secrets."hysteria2/tls-key".path}"
            ];
            ExecStart = "${pkgs.hysteria}/bin/hysteria server -c %d/config";
            Restart = "always";
            RestartSec = "5s";
            AmbientCapabilities = lib.optional (cfg.port < 1024) "CAP_NET_BIND_SERVICE";
          };
        };
      };
    };
}
