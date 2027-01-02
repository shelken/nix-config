{ pkgs, ... }:
let
  lxinwrt = pkgs.linkFarm "luci-theme-lxinwrt" [
    {
      name = "luci-theme-lxinwrt_1.0.0-r1.apk";
      path = pkgs.fetchurl {
        url = "https://github.com/52Lxcloud/luci-theme-lxinwrt/releases/download/v1.0.0/luci-theme-lxinwrt-1.0.0-r1.apk";
        hash = "sha256-164Lqsi/JbRDYNmgio2dhcKoqo2ntE33PStsrgmlfLo=";
      };
    }
  ];
in
{
  uci.packages = [
    "luci-i18n-argon-config-zh-cn"
    "luci-theme-argon"
  ];
  uci.packageSources.localPackages = [
    "${lxinwrt}/luci-theme-lxinwrt_1.0.0-r1.apk"
  ];
  uci.rawUci = [
    "uci set luci.themes.LxinWrt='/luci-static/lxinwrt'"
    "uci set luci.main.mediaurlbase='/luci-static/lxinwrt'"
    "uci commit luci"
  ];
}
