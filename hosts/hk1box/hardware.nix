{
  config,
  lib,
  pkgs,
  ...
}:
#  设备树：主线没有 HK1，用 unifreq 维护的 dts（./dts，来源见 README），
#          稀疏拉取主线同大版本 dtsi/dt-bindings 头文件直接编，避免每次内核小版本升级下载完整 kernel.src
let
  dtbName = "amlogic/meson-sm1-hk1box-vontar-x3.dtb";
  dtbSourceVersion = "6.18.65";

  dtbHeaders = pkgs.fetchFromGitHub {
    owner = "gregkh";
    repo = "linux";
    tag = "v${dtbSourceVersion}";
    nonConeMode = true;
    sparseCheckout = [
      "/arch/arm64/boot/dts/amlogic/"
      "/include/dt-bindings/"
      "/include/uapi/linux/input-event-codes.h"
      "/scripts/dtc/include-prefixes/"
    ];
    hash = "sha256-7aYzDSO8TOVXN9IR7yP6ihsCehrdsCIjPfshrRd1eOY=";
  };

  dtbs =
    pkgs.runCommand "hk1box-dtbs-${dtbSourceVersion}"
      {
        nativeBuildInputs = [
          pkgs.dtc
          pkgs.mcpp
        ];
      }
      ''
        mkdir -p $out/amlogic
        mcpp -a -N -I ${dtbHeaders}/arch/arm64/boot/dts/amlogic \
          -I ${dtbHeaders}/scripts/dtc/include-prefixes -D__DTS__ \
          ${./dts/meson-sm1-hk1box-vontar-x3.dts} \
          | dtc -I dts -O dtb -@ -o $out/${dtbName}
      '';
in
{
  assertions = [
    {
      assertion =
        lib.versions.majorMinor dtbSourceVersion
        == lib.versions.majorMinor config.boot.kernelPackages.kernel.version;
      message = "hk1box: dtbSourceVersion (${dtbSourceVersion}) 与内核大版本 (${config.boot.kernelPackages.kernel.version}) 不一致，请同步更新 hosts/hk1box/hardware.nix 的 dtbHeaders";
    }
  ];

  hardware.deviceTree = {
    enable = true;
    dtbSource = dtbs;
    # 写成 extlinux 的 FDT 行：主线 u-boot 的 fdtfile 是 X96 Max+ 的，必须显式指定
    name = dtbName;
  };

  boot.kernelParams = [
    "console=tty0"
    "console=ttyAML0,115200n8"
  ];

  # 根分区在 eMMC（装好后）或 U 盘（试机镜像）上，initrd 要带上对应驱动。
  # 这些在 arm64 defconfig 里大多是 =y，编进内核的会被跳过，列出来只为换内核时不漏
  boot.initrd.availableKernelModules = [
    "meson_gx_mmc"
    "dwc3"
    "dwc3_meson_g12a"
    "phy_meson_g12a_usb2"
    "phy_meson_g12a_usb3_pcie"
    "xhci_plat_hcd"
    "usb_storage"
    "uas"
  ];

  boot.loader = {
    grub.enable = false;
    generic-extlinux-compatible = {
      enable = true;
      # /boot 是 512M 的 FAT，每代约 60M（内核 + initrd + dtb）
      configurationLimit = 5;
    };
  };
}
