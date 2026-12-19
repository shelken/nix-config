{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) types;
  inherit (import ../hardware.nix) wanDevice;
  limits = config.deviceLimits;
  enabled = limits != { };
  directory = "/etc/nuci-device-limits";
  rulesPath = "${directory}/rules.nft";
  bindingsPath = "${directory}/offload.sh";

  octet = "(0|[1-9][0-9]?|1[0-9][0-9]|2[0-4][0-9]|25[0-5])";
  directions = [
    "downloadMbps"
    "uploadMbps"
  ];
  validDevice =
    ip: rates:
    builtins.match "${octet}([.]${octet}){3}" ip != null
    && rates != { }
    && builtins.removeAttrs rates directions == { };

  addresses = lib.concatStringsSep ", " (builtins.attrNames limits);
  rate = mbps: toString (mbps * 125000);
  rules = lib.concatStrings (
    lib.mapAttrsToList (
      ip: rates:
      lib.optionalString (rates ? downloadMbps) ''
        insert rule inet fw4 forward iifname "${wanDevice}" ip daddr ${ip} limit rate over ${rate rates.downloadMbps} bytes/second counter drop
      ''
      + lib.optionalString (rates ? uploadMbps) ''
        insert rule inet fw4 forward oifname "${wanDevice}" ip saddr ${ip} limit rate over ${rate rates.uploadMbps} bytes/second counter drop
      ''
    ) limits
  );
in
{
  options.deviceLimits = lib.mkOption {
    type = types.addCheck (types.attrsOf (types.attrsOf types.ints.positive)) (
      devices: lib.all (ip: validDevice ip devices.${ip}) (builtins.attrNames devices)
    );
    default = { };
    description = "按设备 IPv4 地址限制主 WAN 速率，可单独设置 downloadMbps 或 uploadMbps。";
  };

  config.uci = {
    remove = lib.optionals (!enabled) [
      "firewall.device_limits"
      "firewall.device_offload"
    ];

    settings.firewall = lib.mkIf enabled {
      device_limits = {
        _type = "include";
        type = "nftables";
        position = "ruleset-append";
        path = rulesPath;
      };
      device_offload = {
        _type = "include";
        type = "script";
        fw4_compatible = "1";
        path = bindingsPath;
      };
    };

    files =
      if !enabled then
        [
          {
            path = directory;
            source = pkgs.emptyDirectory;
          }
        ]
      else
        [
          {
            path = rulesPath;
            keep = true;
            content = ''
              add flowtable inet fw4 ft { hook ingress priority 0; flags offload; counter; }
              insert rule inet fw4 forward meta nfproto ipv6 meta l4proto { tcp, udp } flow add @ft
              insert rule inet fw4 forward ip saddr != { ${addresses} } ip daddr != { ${addresses} } meta l4proto { tcp, udp } flow add @ft
              ${rules}
            '';
          }
          {
            path = bindingsPath;
            keep = true;
            content = ''
              devices=$(ucode -e '
                let fw4 = require("fw4");
                fw4.state = fw4.read_state();
                fw4.state.defaults = { flow_offloading_hw: true };
                let devices = fw4.resolve_hw_offload_devices();
                if (length(devices)) print(fw4.set(devices, true));
              ') || exit 1
              [ -n "$devices" ] || exit 1
              nft -f - <<EOF
              add flowtable inet fw4 ft { hook ingress priority 0; devices = $devices; flags offload; counter; }
              EOF
            '';
          }
        ];
  };
}
