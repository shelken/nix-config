{
  # ImmortalWrt：argon 主题与 luci-app-zerotier 只在它的源里，官方 ASU 不接受外部源
  server = "https://sysupgrade.immortalwrt.org";
  # renovate: datasource=github-tags depName=immortalwrt/immortalwrt
  version = "25.12.3";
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

  extraPackages = [
    {
      name = "luci-theme-lxinwrt";
      url = "https://github.com/52Lxcloud/luci-theme-lxinwrt/releases/download/v1.0.0/luci-theme-lxinwrt-1.0.0-r1.apk";
      sha256 = "d7ae0baac8bf25b44360d9a08a8d9d85c2a8aa8da7b44df73d2b6cae09a57cba";
    }
  ];
}
