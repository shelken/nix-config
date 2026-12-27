{
  config,
  ...
}:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.singbox-config ];

  flake.modules.homeManager.singbox-config =
    {
      pkgs,
      myvars,
      secretVars,
      ...
    }:
    let
      inherit (myvars.networking.hostAddress) hk1box router-mine sakamoto;

      commonSubs = [
        "{{ op://Projects/proxy/subs-miaona }}"
      ];

      commonNodes = [
        "{{ op://Projects/proxy/vps-hy2 }}"
        "{{ op://Projects/proxy/vps-hy2-v6 }}"
        "{{ op://Projects/proxy/vps-hy2-oc }}"
        "{{ op://Projects/proxy/vps-hy2-oc-v6 }}"
        "{{ op://Projects/proxy/vps-anytls }}"
        "{{ op://Projects/proxy/vps-anytls-v6 }}"
        "{{ op://Projects/proxy/1024proxy }}"
      ];

      routerOverlay = {
        inbounds = [
          {
            type = "mixed";
            tag = "lan-mixed-in";
            listen = hk1box.address;
            listen_port = 2081;
            bind_interface = hk1box.interface;
          }
        ];
        services = [
          {
            type = "api";
            tag = "rpc-api";
            listen = "0.0.0.0";
            listen_port = 9091;
            secret = "{{ op://Projects/proxy/clash-secret }}";
          }
        ];
        experimental = {
          clash_api = {
            external_controller = "0.0.0.0:9090";
            secret = "{{ op://Projects/proxy/clash-secret }}";
          };
        };
        dns = {
          servers = [
            {
              type = "udp";
              tag = "dns-lan";
              server = router-mine.address;
            }
          ];
          rules = [
            {
              inbound = [ "tun-in" ];
              source_ip_cidr = [ "${sakamoto.address}/32" ];
              server = "dns-proxy";
            }
          ];
        };
        route = {
          rules = [
            {
              inbound = [ "tun-in" ];
              source_ip_cidr = [
                "${hk1box.address}/32"
                "198.51.100.1/30"
                "fdfe:dcba:9876::1/126"
              ];
              action = "bypass";
              outbound = "direct";
            }
            {
              inbound = [ "tun-in" ];
              ip_cidr = [ "223.5.5.5/32" ];
              port = [ 53 ];
              network = [
                "udp"
                "tcp"
              ];
              action = "bypass";
              outbound = "direct";
            }
            {
              inbound = [ "tun-in" ];
              port = [ 53 ];
              network = [
                "udp"
                "tcp"
              ];
              action = "hijack-dns";
            }
          ];
        };
      };

      mkTemplate =
        name: extra:
        pkgs.runCommand "${name}.yaml"
          {
            nativeBuildInputs = [
              pkgs.jq
              pkgs.remarshal
            ];
            value = {
              subs = commonSubs;
              nodes = commonNodes;
            }
            // extra;
            preferLocalBuild = true;
            __structuredAttrs = true;
          }
          ''
            if jq -e '.value | has("overlay")' "$NIX_ATTRS_JSON_FILE" >/dev/null; then
              overlay=$(jq '.value.overlay' "$NIX_ATTRS_JSON_FILE")
              jq --arg overlay "$overlay" '.value | .overlay = $overlay' "$NIX_ATTRS_JSON_FILE"
            else
              jq '.value' "$NIX_ATTRS_JSON_FILE"
            fi | remarshal --from json --to yaml --yaml-style-newline '|' --width inf -o "$out"
          '';

      templatesDir = pkgs.linkFarm "singbox-config-templates" [
        {
          name = "mac.yaml";
          path = mkTemplate "mac" {
            template_url = "https://raw.githubusercontent.com/shelken/proxy/main/config/sing-box/template.json";
          };
        }
        {
          name = "ios.yaml";
          path = mkTemplate "ios" {
            template_url = "https://raw.githubusercontent.com/shelken/proxy/main/config/sing-box/template-ios.json";
          };
        }
        {
          name = "router.yaml";
          path = mkTemplate "router" {
            template_url = "https://raw.githubusercontent.com/shelken/proxy/main/config/sing-box/template-router.json";
            overlay = routerOverlay;
          };
        }
      ];

      script = pkgs.writeShellApplication {
        name = "singbox-config";
        runtimeInputs = [
          pkgs.coreutils
          pkgs._1password-cli
        ];
        runtimeEnv = {
          TEMPLATES_DIR = "${templatesDir}";
          MAIN_DOMAIN = secretVars.mainDomain;
        };
        text = builtins.readFile ./singbox-config.sh;
      };
    in
    {
      programs.mise.globalConfig.tools = {
        "github:shelken/proxy" = {
          version = "latest";
          matching = "sbtools";
          minimum_release_age = "0h";
        };
      };

      home.packages = [ script ];
    };
}
