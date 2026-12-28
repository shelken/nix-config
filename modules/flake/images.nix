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
        btrfsOpts = [
          "compress=zstd"
          "noatime"
        ];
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
                      ESP = {
                        type = "EF00";
                        label = "ESP";
                        size = "1G";
                        content = {
                          type = "filesystem";
                          format = "vfat";
                          extraArgs = [
                            "-n"
                            "ESP"
                          ];
                          mountpoint = "/boot";
                          mountOptions = [ "umask=0077" ];
                        };
                      };
                      root = {
                        label = "nixos";
                        size = "100%";
                        content = {
                          type = "btrfs";
                          extraArgs = [
                            "-f"
                            "-L"
                            "nixos"
                          ];
                          subvolumes = {
                            "@root" = {
                              mountpoint = "/";
                              mountOptions = btrfsOpts;
                            };
                            "@home" = {
                              mountpoint = "/home";
                              mountOptions = btrfsOpts;
                            };
                            "@nix" = {
                              mountpoint = "/nix";
                              mountOptions = btrfsOpts;
                            };
                            "@log" = {
                              mountpoint = "/var/log";
                              mountOptions = btrfsOpts;
                            };
                            "@persist" = {
                              mountpoint = "/persist";
                              mountOptions = btrfsOpts;
                            };
                          };
                        };
                      };
                    };
                  };
                };
              };

              fileSystems = {
                "/" = {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "btrfs";
                  options = [ "subvol=@root" ] ++ btrfsOpts;
                  autoResize = true;
                };
                "/home" = {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "btrfs";
                  options = [ "subvol=@home" ] ++ btrfsOpts;
                };
                "/nix" = {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "btrfs";
                  options = [ "subvol=@nix" ] ++ btrfsOpts;
                };
                "/var/log" = {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "btrfs";
                  options = [ "subvol=@log" ] ++ btrfsOpts;
                };
                "/persist" = {
                  device = "/dev/disk/by-label/nixos";
                  fsType = "btrfs";
                  options = [ "subvol=@persist" ] ++ btrfsOpts;
                  neededForBoot = true;
                };
                "/boot" = {
                  device = "/dev/disk/by-label/ESP";
                  fsType = "vfat";
                  options = [ "umask=0077" ];
                };
              };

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
