{
  # ImmortalWrt：argon 主题与 luci-app-zerotier 只在它的源里，官方 ASU 不接受外部源
  server = "https://sysupgrade.immortalwrt.org";
  # renovate: datasource=github-tags depName=immortalwrt/immortalwrt
  version = "25.12.2";
  target = "ramips/mt7621";
  # 机型以出厂分区为准：`strings /dev/mtd2 | grep ^model=`
  profile = "xiaomi_mi-router-cr6608";

  packages = [
    "luci-theme-argon"
    "luci-i18n-argon-config-zh-cn"
    "luci-i18n-base-zh-cn"
    "luci-i18n-firewall-zh-cn"
    "luci-i18n-package-manager-zh-cn"
  ];
}
