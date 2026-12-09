{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
#  不用 modules/features/system/disko.nix 的现成布局：那里都是 GPT。晶晨的 bootloader
#  从 eMMC 的 LBA 1（第 512 字节）开始，GPT 头恰好也写在 LBA 1，一写就把厂商 u-boot 覆盖掉；
#  MBR 只占 LBA 0（disko 抹盘时清零的前 440 字节也在这里），所以只能用 MBR，
#  disko 里 MBR 只有旧式 table 类型（求值时会打印一条 legacy 警告，属预期）。
#  前 68MiB 留空：厂商 bootloader、env 与 Android 的保留分区表都在这一段，
#  与 ophub 的 openwrt-install-amlogic 对 s905x3 的布局一致（BLANK1=68）。
#  设备用 by-path：eMMC 固定挂在 sd_emmc_c（mmc@ffe07000）上，插不插 SD 卡都不会变号
let
  bootfs = pkgs.callPackage ./bootfs.nix { };
in
{
  imports = [ inputs.disko.nixosModules.disko ];

  disko.devices.disk.emmc = {
    type = "disk";
    device = "/dev/disk/by-path/platform-ffe07000.mmc";
    content = {
      type = "table";
      format = "msdos";
      partitions = [
        {
          name = "boot";
          start = "68MiB";
          end = "580MiB";
          fs-type = "fat32";
          bootable = true;
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        }
        {
          name = "root";
          start = "580MiB";
          end = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        }
      ];
    };
  };

  # EXTERNAL: 厂商 u-boot 开机须从 eMMC 第 1 分区根目录读 emmc_autoscript 与 u-boot.emmc，随每次 bootloader 安装一并补齐
  system.build.installBootLoader = lib.mkForce (
    pkgs.writeShellScript "install-hk1box-bootloader" ''
      set -e
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} -d /boot -c "$@"
      install -m 0644 ${bootfs}/emmc_autoscript ${bootfs}/u-boot.emmc /boot/
    ''
  );
}
