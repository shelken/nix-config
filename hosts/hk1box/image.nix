{
  inputs,
  self,
  lib,
  mylib,
  myvars,
  secretVars,
  pkgs,
  ...
}:
let
  bootfs = pkgs.callPackage ./bootfs.nix { };
  specialArgs = {
    inherit
      inputs
      self
      mylib
      myvars
      secretVars
      ;
  };
  baseModules = [
    self.modules.nixos.core
    self.modules.nixos.server-minimal
    ./base.nix
  ];
  kexecSystem = mylib.nixosSystem {
    inherit
      inputs
      lib
      mylib
      myvars
      specialArgs
      ;
    name = "hk1box";
    system = pkgs.stdenv.hostPlatform.system;
    withHomeManager = false;
    nixos-modules = baseModules ++ [
      (
        {
          config,
          lib,
          modulesPath,
          pkgs,
          ...
        }:
        let
          interface = myvars.networking.hostAddress.hk1box.interface;
          kexec = lib.getExe' pkgs.kexec-tools "kexec";
          init = builtins.unsafeDiscardStringContext "${config.system.build.toplevel}/init";
          cmdline = lib.escapeShellArg "init=${init} ${toString config.boot.kernelParams}";
        in
        {
          imports = [ "${modulesPath}/installer/netboot/netboot.nix" ];

          system.nixos.variant_id = "installer";
          networking.hostName = lib.mkForce "nixos-installer";
          networking.firewall.enable = false;
          hardware.enableAllHardware = lib.mkForce false;
          boot.kexec.enable = false;
          netboot.squashfsCompression = "zstd -Xcompression-level 3";
          # EXTERNAL: squashfs 已压缩，避免 makeInitrdNG 再用默认 zstd -10 二次压缩消耗小核 CPU
          boot.initrd.compressor = "cat";
          system.tools = {
            nixos-install.enable = true;
            nixos-enter.enable = true;
          };

          system.build.kexecBoot = pkgs.writeShellScript "kexec-boot-hk1box" ''
            set -euo pipefail
            phy=/sys/class/net/${interface}/phydev
            id=$(<"$phy/phy_id")
            node=$(readlink -f "$phy/of_node")
            dtb=$(mktemp /run/hk1box-kexec.XXXXXX)
            trap 'rm -f "$dtb"' EXIT
            cat /sys/firmware/fdt > "$dtb"
            ${pkgs.dtc}/bin/fdtput -t s "$dtb" "''${node#/sys/firmware/devicetree/base}" compatible \
              "ethernet-phy-id''${id:2:4}.''${id:6:4}" ethernet-phy-ieee802.3-c22

            ${kexec} -c -l \
              ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} \
              --initrd=${config.system.build.netbootRamdisk}/initrd \
              --dtb="$dtb" \
              --command-line=${cmdline}
            trap '${kexec} -c -u' ERR
            systemd-run --collect --unit=hk1box-kexec --setenv=PATH="$PATH" ${pkgs.runtimeShell} -ec '
              sleep 2
              if ip link set dev ${interface} down && systemctl kexec; then
                exit 0
              fi
              ip link set dev ${interface} up
              ${kexec} -c -u
              exit 1
            '
          '';
        }
      )
    ];
  };
  usbSystem = mylib.nixosSystem {
    inherit
      inputs
      lib
      mylib
      myvars
      specialArgs
      ;
    name = "hk1box";
    system = pkgs.stdenv.hostPlatform.system;
    withHomeManager = false;
    nixos-modules = baseModules ++ [
      (
        {
          config,
          lib,
          modulesPath,
          ...
        }:
        {
          # EXTERNAL: 不用现成 sd-image-aarch64.nix（带树莓派固件与 ttyAMA0），只取底层 sd-image.nix 并关掉全量 linux-firmware
          imports = [ "${modulesPath}/installer/sd-card/sd-image.nix" ];

          hardware.enableAllHardware = lib.mkForce false;
          system.tools = {
            nixos-install.enable = true;
            nixos-enter.enable = true;
          };
          image.baseName = "hk1box-usb";
          sdImage = {
            populateFirmwareCommands = ''
              cp ${bootfs}/aml_autoscript ${bootfs}/s905_autoscript ${bootfs}/u-boot.ext firmware/
            '';
            populateRootCommands = ''
              mkdir -p ./files/boot
              ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
            '';
          };

        }
      )
    ];
  };
in
{
  system.build.usbImage = usbSystem.config.system.build.sdImage.overrideAttrs (old: {
    passthru = (old.passthru or { }) // {
      config = usbSystem.config;
    };
  });
  system.build.kexecBoot = kexecSystem.config.system.build.kexecBoot.overrideAttrs (old: {
    passthru = (old.passthru or { }) // {
      config = kexecSystem.config;
    };
  });
}
