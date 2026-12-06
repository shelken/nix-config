{ config, ... }:
let
  certDir = "/data/docker/sing-box/cert";
in
{
  sops.secrets = {
    "anytls/password" = { };
    "anytls/server-name" = { };
  };

  sops.templates."anytls.env" = {
    content = ''
      SERVER_NAME=${config.sops.placeholder."anytls/server-name"}
    '';
    restartUnits = [ "docker-anytls.service" ];
  };

  sops.templates."anytls-config.json" = {
    content = ''
      {
        "log": {
          "level": "warn",
          "timestamp": true
        },
        "dns": {
          "servers": [
            {
              "type": "udp",
              "tag": "local",
              "server": "127.0.0.1",
              "server_port": 53
            }
          ],
          "strategy": "prefer_ipv4"
        },
        "inbounds": [
          {
            "type": "anytls",
            "tag": "anytls-in",
            "listen": "::",
            "listen_port": 5444,
            "users": [
              {
                "name": "sammy",
                "password": "${config.sops.placeholder."anytls/password"}"
              }
            ],
            "tls": {
              "enabled": true,
              "server_name": "${config.sops.placeholder."anytls/server-name"}",
              "certificate_path": "/etc/sing-box/cert/cert.pem",
              "key_path": "/etc/sing-box/cert/key.pem"
            }
          }
        ],
        "outbounds": [
          {
            "type": "direct",
            "tag": "direct",
            "domain_resolver": "local"
          }
        ],
        "route": {
          "rules": [
            {
              "action": "sniff"
            },
            {
              "protocol": "bittorrent",
              "action": "reject"
            }
          ],
          "final": "direct"
        }
      }
    '';
    restartUnits = [ "docker-anytls.service" ];
  };

  virtualisation.oci-containers.containers.anytls = {
    image = "ghcr.io/sagernet/sing-box:v1.14.8@sha256:7dc4b49550831228d5160ead9acdff7833e5bc3c5ed843723b2adfa6147f765c";
    autoStart = true;
    entrypoint = "/entrypoint.sh";
    environmentFiles = [ config.sops.templates."anytls.env".path ];
    volumes = [
      "${config.sops.templates."anytls-config.json".path}:/etc/sing-box/config.json:ro"
      "${./entrypoint.sh}:/entrypoint.sh:ro"
      "${certDir}:/etc/sing-box/cert"
    ];
    extraOptions = [ "--network=host" ];
    labels = {
      "homepage.group" = "VPS";
      "homepage.name" = "anytls";
      "homepage.icon" = "https://avatars.githubusercontent.com/u/83217677";
      "homepage.description" = "AnyTLS";
    };
  };
}
