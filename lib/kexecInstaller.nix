{
  lib,
  mylib,
  myvars,
  specialArgs,
  name,
  system,
  modules,
  extraPackages ? [ ],
  squashfsCompression ? "zstd -Xcompression-level 6",
}:
let
  kexecSystem = mylib.nixosSystem {
    inherit
      mylib
      myvars
      specialArgs
      system
      name
      ;
    inputs = specialArgs.inputs;
    withHomeManager = false;
    nixos-modules = modules ++ [
      (
        {
          config,
          lib,
          modulesPath,
          pkgs,
          ...
        }:
        let
          kernelFile = config.system.boot.loader.kernelFile;
          hasDtb = config.hardware.deviceTree.enable && config.hardware.deviceTree.name != null;
          dtbFile = lib.optionalString hasDtb (baseNameOf config.hardware.deviceTree.name);
          dtbSrc = lib.optionalString hasDtb "${config.hardware.deviceTree.package}/${config.hardware.deviceTree.name}";
          kexecRun = pkgs.writeShellScript "kexec-run" ''
            set -euo pipefail

            kexec_extra_flags=""
            while (($#)); do
              case "$1" in
                --kexec-extra-flags)
                  if (($# < 2)); then
                    echo "kexec-run: --kexec-extra-flags requires an argument" >&2
                    exit 2
                  fi
                  kexec_extra_flags="$2"
                  shift 2
                  ;;
                --kexec-extra-flags=*)
                  kexec_extra_flags="''${1#--kexec-extra-flags=}"
                  shift
                  ;;
                *)
                  echo "kexec-run: unknown argument: $1" >&2
                  exit 2
                  ;;
              esac
            done

            if ! command -v kexec >/dev/null 2>&1; then
              echo "kexec not found: please install kexec-tools" >&2
              exit 1
            fi

            script_dir=$(cd -- "$(dirname -- "''${BASH_SOURCE[0]}")" && pwd)
            extra_args=()
            if [[ -n "$kexec_extra_flags" ]]; then
              read -r -a extra_args <<<"$kexec_extra_flags"
            fi
            dtb_args=()
            ${lib.optionalString hasDtb ''
              dtb_args=(--dtb="$script_dir/${dtbFile}")
            ''}

            kexec "''${extra_args[@]}" -l "$script_dir/${kernelFile}" \
              --initrd="$script_dir/initrd" \
              "''${dtb_args[@]}" \
              --append="init=${config.system.build.toplevel}/init ${toString config.boot.kernelParams}"

            echo "machine will boot into nixos"
            sync
            kexec -e
          '';
        in
        {
          imports = [ "${modulesPath}/installer/netboot/netboot.nix" ];

          networking.hostName = lib.mkForce "nixos-installer";
          networking.firewall.enable = false;
          hardware.enableAllHardware = lib.mkForce false;
          services.openssh.enable = true;

          system.tools = {
            nixos-install.enable = true;
            nixos-enter.enable = true;
          };

          netboot.squashfsCompression = squashfsCompression;

          nix.settings = {
            experimental-features = [
              "nix-command"
              "flakes"
            ];
            trusted-users = [ "root" ];
          };

          environment.systemPackages =
            with pkgs;
            [
              btrfs-progs
              dosfstools
              e2fsprogs
              gitMinimal
              gptfdisk
              kexec-tools
              parted
              rsync
              util-linux
            ]
            ++ extraPackages;

          system.build.anywhereKexecTree = pkgs.linkFarm "kexec-tree-${name}" (
            [
              {
                name = "kexec/run";
                path = kexecRun;
              }
              {
                name = "kexec/${kernelFile}";
                path = "${config.system.build.kernel}/${kernelFile}";
              }
              {
                name = "kexec/initrd";
                path = "${config.system.build.netbootRamdisk}/initrd";
              }
            ]
            ++ lib.optional hasDtb {
              name = "kexec/${dtbFile}";
              path = dtbSrc;
            }
          );

          system.build.anywhereKexecTarball = pkgs.runCommand "kexec-${name}.tar" { } ''
            tar -chf "$out" -C ${config.system.build.anywhereKexecTree} kexec
          '';
        }
      )
    ];
  };
in
{
  inherit (kexecSystem) config;
  kexecTree = kexecSystem.config.system.build.anywhereKexecTree;
  tarball = kexecSystem.config.system.build.anywhereKexecTarball.overrideAttrs (old: {
    passthru = (old.passthru or { }) // {
      inherit (kexecSystem) config;
      kexecTree = kexecSystem.config.system.build.anywhereKexecTree;
    };
  });
}
