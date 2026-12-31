{ config, inputs, ... }:
{
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.impermanence-options ];
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.impermanence ];

  flake.modules.nixos.impermanence-options =
    { lib, ... }:
    {
      options.shelken.impermanence = {
        enable = lib.mkEnableOption "Btrfs @root 空快照回滚与 impermanence 持久化";
        directories = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str (lib.types.attrsOf lib.types.anything));
          default = [ ];
        };
        files = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str (lib.types.attrsOf lib.types.anything));
          default = [ ];
        };
      };
    };

  flake.modules.nixos.impermanence =
    {
      config,
      lib,
      mylib,
      options,
      pkgs,
      utils,
      ...
    }:
    let
      cfg = config.shelken.impermanence;
      persistDir = mylib.btrfsLayout.persistDir;
      rootSubvolume = mylib.btrfsLayout.rootSubvolume;
      oldRootsDir = "@old_roots";
      oldRootsKeepCount = 10;
      oldRootsMaxAgeDays = 14;
      minValidYear = 2026;
      rootDevice = config.fileSystems."/".device or "";
      deviceUnit = "${utils.escapeSystemdPath rootDevice}.device";
      hasPrivateStateDirs = builtins.any (
        d: lib.hasPrefix "/var/lib/private/" (if builtins.isString d then d else d.directory)
      ) cfg.directories;
    in
    {
      imports = [ inputs.impermanence.nixosModules.impermanence ];

      config = lib.mkIf cfg.enable (
        lib.mkMerge [
          {
            assertions = [
              {
                assertion = rootDevice != "";
                message = "impermanence: 未能确定根设备，请配置 fileSystems.\"/\".device";
              }
              {
                assertion = (config.fileSystems."/".fsType or "") == "btrfs";
                message = "impermanence: 仅支持 btrfs 根文件系统";
              }
              {
                assertion =
                  (config.fileSystems ? ${persistDir}) && (config.fileSystems.${persistDir}.neededForBoot or false);
                message = "impermanence: ${persistDir} 必须在 fileSystems 中挂载且设置 neededForBoot = true";
              }
            ]
            ++ lib.optional (options ? sops) {
              assertion = lib.hasPrefix "${persistDir}/" (toString config.sops.age.keyFile);
              message = "impermanence: sops.age.keyFile 必须位于 ${persistDir}/ 下，当前为 ${toString config.sops.age.keyFile}";
            }
            ++ lib.optional (config.boot.loader.grub.enable or false) {
              assertion = config.fileSystems ? "/boot";
              message = "impermanence: GRUB 引导必须将 /boot 置于独立分区或非易失子卷（如 btrfs 的 @boot）";
            };

            boot.initrd.systemd.services.btrfs-rollback = {
              description = "Rollback Btrfs root subvolume on boot";
              wantedBy = [ "initrd.target" ];
              requires = lib.optionals (rootDevice != "") [ deviceUnit ];
              after = lib.optionals (rootDevice != "") [ deviceUnit ] ++ [ "local-fs-pre.target" ];
              before = [ "sysroot.mount" ];
              unitConfig.DefaultDependencies = "no";
              serviceConfig.Type = "oneshot";
              path = [
                pkgs.btrfs-progs
                pkgs.coreutils
                pkgs.util-linux
              ];
              script = ''
                set -eu
                device=${lib.escapeShellArg rootDevice}
                root_subvol=${lib.escapeShellArg rootSubvolume}
                old_roots_subvol=${lib.escapeShellArg oldRootsDir}
                mount_point="/btrfs_tmp"

                mkdir -p "$mount_point"
                trap 'umount "$mount_point" 2>/dev/null || true' EXIT
                mount -t btrfs -o subvolid=5 "$device" "$mount_point"

                if [ -e "$mount_point/$root_subvol" ]; then
                  mkdir -p "$mount_point/$old_roots_subvol"
                  timestamp="$(date -u +%Y-%m-%dT%H-%M-%SZ)"
                  target="$mount_point/$old_roots_subvol/$timestamp"
                  if [ -e "$target" ]; then
                    seq=1
                    while [ -e "$target-$seq" ]; do
                      seq=$((seq + 1))
                    done
                    target="$target-$seq"
                  fi
                  mv "$mount_point/$root_subvol" "$target"
                fi

                btrfs subvolume create "$mount_point/$root_subvol"

                old_roots_dir="$mount_point/$old_roots_subvol"
                if [ -d "$old_roots_dir" ]; then
                  year="$(date -u +%Y)"
                  now_epoch="$(date -u +%s)"
                  cutoff_epoch=$((now_epoch - ${toString (oldRootsMaxAgeDays * 86400)}))
                  idx=0
                  printf '%s\n' "$old_roots_dir"/* | sort -r | while IFS= read -r entry; do
                    [ -d "$entry" ] || continue
                    idx=$((idx + 1))
                    if [ "$idx" -le ${toString oldRootsKeepCount} ]; then
                      continue
                    fi
                    mtime_epoch="$(stat -c %Y "$entry" 2>/dev/null)" || continue
                    if [ "$year" -ge ${toString minValidYear} ] && [ "$mtime_epoch" -lt "$cutoff_epoch" ]; then
                      btrfs subvolume delete --recursive "$entry" || printf 'btrfs-rollback: failed to delete %s\n' "$entry" >&2
                    fi
                  done
                fi
              '';
            };

            systemd.tmpfiles.rules = lib.mkIf hasPrivateStateDirs [
              "z /var/lib/private 0700 root root -"
              "z ${persistDir}/var/lib/private 0700 root root -"
            ];

            environment.persistence.${persistDir} = {
              enable = true;
              hideMounts = true;
              directories = [
                "/var/lib/nixos"
                "/var/lib/systemd"
              ]
              ++ lib.optional (!(config.fileSystems ? "/var/log")) "/var/log"
              ++ cfg.directories;
              files = [
                "/etc/machine-id"
              ]
              ++ lib.optionals config.services.openssh.enable (
                lib.concatMap (k: [
                  k.path
                  "${k.path}.pub"
                ]) config.services.openssh.hostKeys
              )
              ++ cfg.files;
            };
          }

          (lib.optionalAttrs (options ? sops) {
            sops.age.keyFile = "${persistDir}/var/lib/sops-nix/key.txt";
          })
        ]
      );
    };
}
