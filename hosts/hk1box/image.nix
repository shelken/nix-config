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
  diskId = "2178694e";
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
  usbSystem = mylib.nixosSystem {
    inherit
      inputs
      lib
      mylib
      myvars
      specialArgs
      ;
    system = pkgs.stdenv.hostPlatform.system;
    nixos-modules = [
      self.modules.nixos.image-minimal
      ./base.nix
      (
        {
          config,
          lib,
          modulesPath,
          pkgs,
          ...
        }:
        let
          squashfs = pkgs.callPackage "${modulesPath}/../lib/make-squashfs.nix" {
            storeContents = [ config.system.build.toplevel ];
            comp = "zstd -Xcompression-level 6";
          };
        in
        {
          imports = [ "${modulesPath}/image/file-options.nix" ];

          system.nixos.tags = [ "usb-rescue" ];
          image = {
            baseName = "hk1box-usb";
            extension = "img.zst";
            filePath = "sd-image/${config.image.fileName}";
          };

          boot.initrd = {
            availableKernelModules = [
              "squashfs"
              "overlay"
            ];
            kernelModules = [ "overlay" ];
          };

          boot.supportedFilesystems = [
            "vfat"
            "ext4"
          ];

          fileSystems = {
            "/" = {
              fsType = "tmpfs";
              options = [ "mode=0755" ];
            };
            "/boot" = {
              device = "/dev/disk/by-label/HK1BOX_USB";
              fsType = "vfat";
              options = [
                "nofail"
                "noauto"
              ];
            };
            "/nix/.ro-store" = {
              device = "/dev/disk/by-partuuid/${diskId}-02";
              fsType = "squashfs";
              options = [ "threads=multi" ];
              neededForBoot = true;
            };
            "/nix/.rw-store" = {
              fsType = "tmpfs";
              options = [ "mode=0755" ];
              neededForBoot = true;
            };
            "/nix/store" = {
              overlay = {
                lowerdir = [ "/nix/.ro-store" ];
                upperdir = "/nix/.rw-store/store";
                workdir = "/nix/.rw-store/work";
              };
            };
          };

          system.tools = {
            nixos-install.enable = true;
            nixos-enter.enable = true;
          };

          environment.systemPackages = with pkgs; [
            dosfstools
            e2fsprogs
            parted
          ];

          systemd.services.register-nix-paths = {
            description = "Register Nix Store Paths";
            unitConfig.DefaultDependencies = false;
            wantedBy = [ "sysinit.target" ];
            before = [
              "sysinit.target"
              "shutdown.target"
              "nix-daemon.socket"
              "nix-daemon.service"
            ];
            after = [ "local-fs.target" ];
            conflicts = [ "shutdown.target" ];
            restartIfChanged = false;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script = ''
              ${lib.getExe' config.nix.package.out "nix-store"} --load-db < /nix/store/nix-path-registration
              touch /etc/NIXOS
              ${lib.getExe' config.nix.package.out "nix-env"} -p /nix/var/nix/profiles/system --set /run/current-system
            '';
          };

          # EXTERNAL: 厂商 u-boot 仅从 FAT32 首分区读 autoscript/u-boot.ext，主线 u-boot 从同一 FAT32 分区读 extlinux.conf，第二分区放只读 zstd SquashFS 消除 ext4 块膨胀与空洞
          system.build.image = pkgs.callPackage (
            {
              stdenv,
              dosfstools,
              libfaketime,
              mtools,
              util-linux,
              zstd,
            }:
            stdenv.mkDerivation {
              name = config.image.fileName;

              nativeBuildInputs = [
                dosfstools
                libfaketime
                mtools
                util-linux
                zstd
              ];

              buildCommand = ''
                mkdir -p "$out/nix-support" "$out/sd-image"
                img="$out/sd-image/${config.image.baseName}.img"
                echo "${pkgs.stdenv.buildPlatform.system}" > "$out/nix-support/system"
                echo "file sd-image $img.zst" >> "$out/nix-support/hydra-build-products"

                mkdir -p ./boot
                install -m 0644 "${bootfs}/aml_autoscript" "${bootfs}/s905_autoscript" "${bootfs}/u-boot.ext" ./boot/
                ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c "${config.system.build.toplevel}" -d ./boot

                gapMiB=8
                bootBytes=$(du -sb ./boot | awk '{ print $1 }')
                bootMiB=$(( (bootBytes / 1048576) + 16 ))
                squashBytes=$(stat -Lc '%s' "${squashfs}")
                squashMiB=$(( (squashBytes + 1048575) / 1048576 ))

                bootSectors=$(( bootMiB * 2048 ))
                squashSectors=$(( squashMiB * 2048 ))
                totalBytes=$(( (gapMiB + bootMiB + squashMiB) * 1048576 ))
                truncate -s "$totalBytes" "$img"

                sfdisk --no-reread --no-tell-kernel "$img" <<EOF
                label: dos
                label-id: 0x${diskId}

                start=''${gapMiB}M, size=''${bootSectors}, type=b, bootable
                start=$((gapMiB + bootMiB))M, size=''${squashSectors}, type=83
                EOF

                eval $(partx "$img" -o START,SECTORS --nr 1 --pairs)
                truncate -s $((SECTORS * 512)) boot_part.img
                mkfs.vfat --invariant -F 32 -i "0x${diskId}" -n HK1BOX_USB boot_part.img

                find ./boot -exec touch --date=2000-01-01 {} +
                (
                  cd ./boot
                  for d in $(find . -type d -mindepth 1 | sort); do
                    faketime "2000-01-01 00:00:00" mmd -i ../boot_part.img "::/$d"
                  done
                  for f in $(find . -type f | sort); do
                    mcopy -pvm -i ../boot_part.img "$f" "::/$f"
                  done
                )
                fsck.vfat -vn boot_part.img
                dd conv=notrunc bs=1M oflag=seek_bytes if=boot_part.img of="$img" seek=$((START * 512))

                eval $(partx "$img" -o START,SECTORS --nr 2 --pairs)
                dd conv=notrunc bs=1M oflag=seek_bytes if="${squashfs}" of="$img" seek=$((START * 512))

                zstd -T"$NIX_BUILD_CORES" --rm "$img"
              '';
            }
          ) { };
        }
      )
    ];
  };
in
{
  system.build.usbImage = usbSystem.config.system.build.image.overrideAttrs (old: {
    passthru = (old.passthru or { }) // {
      config = usbSystem.config;
    };
  });
}
