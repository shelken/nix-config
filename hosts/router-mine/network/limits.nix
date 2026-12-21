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
  scriptPath = "${directory}/apply.sh";
  defaults = config.uci.settings.firewall.defaults or [ ];
  flowOffloadingHw = defaults != [ ] && ((builtins.head defaults).flow_offloading_hw or "0") == "1";

  octet = "(0|[1-9][0-9]?|1[0-9][0-9]|2[0-4][0-9]|25[0-5])";
  deviceType = types.submodule {
    options = {
      downloadMbps = lib.mkOption {
        type = types.nullOr types.ints.positive;
        default = null;
        description = "主 WAN 下载限速（Mbps）";
      };
      uploadMbps = lib.mkOption {
        type = types.nullOr types.ints.positive;
        default = null;
        description = "主 WAN 上传限速（Mbps）";
      };
    };
  };

  addresses = lib.concatStringsSep ", " (builtins.attrNames limits);
  rate = mbps: toString (mbps * 125000);
  rules = lib.concatStringsSep "\n" (
    lib.concatLists (
      lib.mapAttrsToList (
        ip: rates:
        lib.optional (rates.downloadMbps != null)
          ''insert rule inet fw4 forward iifname "${wanDevice}" ip daddr ${ip} limit rate over ${rate rates.downloadMbps} bytes/second counter drop''
        ++
          lib.optional (rates.uploadMbps != null)
            ''insert rule inet fw4 forward oifname "${wanDevice}" ip saddr ${ip} limit rate over ${rate rates.uploadMbps} bytes/second counter drop''
      ) limits
    )
  );
in
{
  options.deviceLimits = lib.mkOption {
    type = types.attrsOf deviceType;
    default = { };
    apply =
      devices:
      let
        ips = builtins.attrNames devices;
        invalidIps = builtins.filter (ip: builtins.match "${octet}([.]${octet}){3}" ip == null) ips;
        emptyIps = builtins.filter (
          ip: devices.${ip}.downloadMbps == null && devices.${ip}.uploadMbps == null
        ) ips;
      in
      if invalidIps != [ ] then
        throw "deviceLimits: 无效的 IPv4 地址: ${lib.concatStringsSep ", " invalidIps}"
      else if emptyIps != [ ] then
        throw "deviceLimits: 必须至少设置 downloadMbps 或 uploadMbps 之一: ${lib.concatStringsSep ", " emptyIps}"
      else
        devices;
    description = "按设备 IPv4 地址限制主 WAN 速率，可单独设置 downloadMbps 或 uploadMbps。";
  };

  config.uci = {
    remove = lib.optionals (!enabled) [ "firewall.device_limits" ];

    settings.firewall = lib.mkIf enabled {
      device_limits = {
        _type = "include";
        type = "script";
        fw4_compatible = "1";
        path = scriptPath;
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
            path = scriptPath;
            keep = true;
            content = ''
              binding=$(ucode -e '
                let fw4 = require("fw4");
                fw4.state = fw4.read_state();
                if (!fw4.state) exit(1);
                fw4.state.defaults = { flow_offloading: true, flow_offloading_hw: ${lib.boolToString flowOffloadingHw} };
                let devices = fw4.resolve_offload_devices();
                if (!length(devices)) exit(1);
                print("devices = ", fw4.set(devices, true), ";");
                if (fw4.default_option("flow_offloading_hw")) print(" flags offload;");
              ') || exit 1
              nft -f - <<EOF
              add flowtable inet fw4 ft { hook ingress priority 0; $binding counter; }
              insert rule inet fw4 forward meta nfproto ipv6 ct state established meta l4proto { tcp, udp } flow add @ft
              insert rule inet fw4 forward ip saddr != { ${addresses} } ip daddr != { ${addresses} } ct state established meta l4proto { tcp, udp } flow add @ft
              ${rules}
              EOF
            '';
          }
        ];
  };
}
