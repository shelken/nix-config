{
  config,
  inputs,
  lib,
  mylib,
  pkgs,
  ...
}:
#  不用 GPT：保留晶晨硬件 bootloader（mmcblk1boot0/1）与 36MiB 处 MPT 分区表时须用 MBR
#  （disko 旧式 table 求值会打印 legacy 警告，属预期）。
#  分区空档参照 ophub 的 BLANK1+BOOT+BLANK2 并按实机 MPT 留足余量（装机前须核对 36MiB MPT）：
#  0–108MiB 避开 reserved（36–100MiB）；108–620MiB 落在 cache 空档；
#  620–1500MiB 避开厂商 u-boot 读写的 env（1236MiB）/misc（1300MiB）至 tee（1486MiB）。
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
          start = "108MiB";
          end = "620MiB";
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
          start = "1500MiB";
          end = "100%";
          inherit (mylib.btrfsLayout.mkDiskoBtrfsRoot { inherit lib; }) content;
        }
      ];
    };
  };

  fileSystems.${mylib.btrfsLayout.persistDir}.neededForBoot = true;

  # EXTERNAL: 厂商 u-boot 开机须从 eMMC 第 1 分区根目录读 emmc_autoscript 与 u-boot.emmc，随每次 bootloader 安装一并补齐
  system.build.installBootLoader = lib.mkForce (
    pkgs.writeShellScript "install-hk1box-bootloader" ''
      set -e
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} -d /boot -c "$@"
      install -m 0644 ${bootfs}/emmc_autoscript ${bootfs}/u-boot.emmc /boot/
    ''
  );
}
