{ config, lib, ... }:
let
  inherit (lib) types;
  inherit (import ../hardware.nix) wanDevice;
  limits = config.deviceLimits;
  enabled = limits != { };
  path = "/etc/device-limits.sh";

  octet = "(0|[1-9][0-9]?|1[0-9][0-9]|2[0-4][0-9]|25[0-5])";
  validDevice =
    ip: rates:
    builtins.match "${octet}([.]${octet}){3}" ip != null
    && rates != { }
    &&
      builtins.removeAttrs rates [
        "downloadMbps"
        "uploadMbps"
      ] == { };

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
    remove = lib.optional (!enabled) "firewall.device_limits";
    settings.firewall.device_limits = lib.mkIf enabled {
      _type = "include";
      type = "script";
      fw4_compatible = "1";
      inherit path;
    };

    files = lib.optional enabled {
      inherit path;
      keep = true;
      content = ''
        set -eu
        digest=$(md5sum ${path})
        marker="device-limits:''${digest%% *}"
        forward=$(nft -a list chain inet fw4 forward)
        case "$forward" in *"$marker"*) exit 0 ;; esac

        handle=$(printf '%s\n' "$forward" | sed -n 's/^[[:space:]]*meta l4proto { tcp, udp } flow add @ft # handle \([0-9]*\)$/\1/p')
        case "$handle" in
          ""|*[!0-9]*) echo "Expected one fw4 offload rule" >&2; exit 1 ;;
        esac

        nft -f - <<EOF
        replace rule inet fw4 forward handle $handle meta l4proto { tcp, udp } ip saddr != { ${addresses} } ip daddr != { ${addresses} } flow add @ft comment "$marker"
        insert rule inet fw4 forward meta nfproto ipv6 meta l4proto { tcp, udp } flow add @ft
        ${rules}
        EOF
      '';
    };
  };
}
