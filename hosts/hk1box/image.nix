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
          hasDtb = config.hardware.deviceTree.enable && config.hardware.deviceTree.name != null;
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
            ${kexec} -c -l \
              ${config.system.build.kernel}/${config.system.boot.loader.kernelFile} \
              --initrd=${config.system.build.netbootRamdisk}/initrd \
              ${lib.optionalString hasDtb "--dtb=${config.hardware.deviceTree.package}/${config.hardware.deviceTree.name}"} \
              --command-line=${cmdline}
            echo "machine will boot into nixos"
            sync
            if [[ -e /dev/kmsg ]]; then
              exec >/dev/kmsg 2>&1 </dev/null
            else
              exec >/dev/null 2>&1 </dev/null
            fi
            nohup sh -c 'sleep 2 && ${kexec} -e' >/dev/null 2>&1 </dev/null &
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
