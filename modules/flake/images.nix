{
  self,
  inputs,
  lib,
  mylib,
  myvars,
  secretVars,
  ...
}:
let
  specialArgs = {
    inherit
      inputs
      self
      mylib
      myvars
      secretVars
      ;
  };
in
{
  perSystem =
    { system, ... }:
    lib.optionalAttrs (lib.hasSuffix "-linux" system) (
      let
        isAarch64 = lib.hasPrefix "aarch64-" system;
        arch = if isAarch64 then "aarch64" else "x86_64";
        imageName = "nixos-efi-${arch}";
        vmSystem = mylib.nixosSystem {
          inherit
            inputs
            mylib
            myvars
            specialArgs
            system
            ;
          withHomeManager = false;
          nixos-modules = [
            inputs.disko.nixosModules.disko
            self.modules.nixos.core
            self.modules.nixos.server-minimal
            self.modules.nixos.qemu-guest
            {
              disko = {
                enableConfig = false;
                memSize = 2048;
                imageBuilder = {
                  imageFormat = "qcow2";
                  extraRootModules = [ "btrfs" ];
                };
                devices.disk.main = {
                  type = "disk";
                  device = "/dev/vda";
                  inherit imageName;
                  imageSize = "8G";
                  content = {
                    type = "gpt";
                    partitions = {
                      ESP = mylib.btrfsLayout.mkEspPartition { withLabel = true; };
                      root = mylib.btrfsLayout.mkDiskoBtrfsRoot {
                        inherit lib;
                        withLabel = true;
                      };
                    };
                  };
                };
              };

              fileSystems = mylib.btrfsLayout.labelFileSystems;

              boot.growPartition = true;
              boot.loader = {
                systemd-boot = {
                  enable = true;
                  configurationLimit = 4;
                };
                efi.canTouchEfiVariables = false;
              };
              boot.kernelParams = [
                "console=tty1"
                (if isAarch64 then "console=ttyAMA0,115200" else "console=ttyS0,115200")
              ];
              system.stateVersion = "26.05";
            }
          ];
        };
      in
      {
        packages.vm-image = vmSystem.config.system.build.diskoImages // {
          passthru = (vmSystem.config.system.build.diskoImages.passthru or { }) // {
            filePath = "${imageName}.qcow2";
            inherit (vmSystem) config;
          };
        };
      }
    );
}
