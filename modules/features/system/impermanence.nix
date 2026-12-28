{ config, inputs, ... }:
{
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.impermanence ];

  flake.modules.nixos.impermanence =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.impermanence;
      effectiveRootDevice =
        if cfg.rootDevice != null then cfg.rootDevice else (config.fileSystems."/".device or null);
      hasPrivateStateDirs = builtins.any (
        d: lib.hasPrefix "/var/lib/private/" (if builtins.isString d then d else d.directory)
      ) cfg.directories;
    in
    {
      imports = [ inputs.impermanence.nixosModules.impermanence ];

      options.shelken.impermanence = {
        enable = lib.mkEnableOption "Btrfs @root 空快照回滚与 impermanence 持久化";
        rootDir = lib.mkOption {
          type = lib.types.str;
          default = "/persist";
        };
        rootDevice = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        rootSubvolume = lib.mkOption {
          type = lib.types.str;
          default = "@root";
        };
        oldRootsDir = lib.mkOption {
          type = lib.types.str;
          default = "@old_roots";
        };
        oldRootsKeepCount = lib.mkOption {
          type = lib.types.ints.positive;
          default = 10;
        };
        oldRootsMaxAgeDays = lib.mkOption {
          type = lib.types.ints.positive;
          default = 14;
        };
        minValidYear = lib.mkOption {
          type = lib.types.ints.positive;
          default = 2026;
        };
        directories = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str (lib.types.attrsOf lib.types.anything));
          default = [ ];
        };
        files = lib.mkOption {
          type = lib.types.listOf (lib.types.either lib.types.str (lib.types.attrsOf lib.types.anything));
          default = [ ];
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = effectiveRootDevice != null && effectiveRootDevice != "";
            message = "impermanence: 未能确定根设备，请配置 fileSystems.\"/\".device 或 shelken.impermanence.rootDevice";
          }
          {
            assertion = (config.fileSystems."/".fsType or "") == "btrfs";
            message = "impermanence: 仅支持 btrfs 根文件系统";
          }
          {
            assertion =
              (config.fileSystems ? ${cfg.rootDir}) && (config.fileSystems.${cfg.rootDir}.neededForBoot or false);
            message = "impermanence: ${cfg.rootDir} 必须在 fileSystems 中挂载且设置 neededForBoot = true";
          }
        ]
        ++ lib.optional (options ? sops) {
          assertion = lib.hasPrefix "${cfg.rootDir}/" (toString config.sops.age.keyFile);
          message = "impermanence: sops.age.keyFile 必须位于 ${cfg.rootDir}/ 下，当前为 ${toString config.sops.age.keyFile}";
        };

        boot.initrd.systemd.services.btrfs-rollback = {
          description = "Rollback Btrfs root subvolume on boot";
          wantedBy = [ "initrd.target" ];
          after = [ "initrd-root-device.target" ];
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
            device=${lib.escapeShellArg (if effectiveRootDevice != null then effectiveRootDevice else "")}
            root_subvol=${lib.escapeShellArg cfg.rootSubvolume}
            old_roots_subvol=${lib.escapeShellArg cfg.oldRootsDir}
            mount_point="/btrfs_tmp"

            mkdir -p "$mount_point"
            trap 'umount "$mount_point" 2>/dev/null || true' EXIT
            mount -t btrfs -o subvolid=5 "$device" "$mount_point"

            delete_subvolume_recursively() {
              btrfs subvolume list -o "$1" | cut -f 9- -d ' ' | while IFS= read -r nested; do
                [ -n "$nested" ] || continue
                delete_subvolume_recursively "$mount_point/$nested"
              done
              btrfs subvolume delete "$1"
            }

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

            old_roots_dir="$mount_point/$old_roots_subvol"
            if [ -d "$old_roots_dir" ]; then
              year="$(date -u +%Y)"
              now_epoch="$(date -u +%s)"
              cutoff_epoch=$((now_epoch - ${toString (cfg.oldRootsMaxAgeDays * 86400)}))
              idx=0
              for name in $(ls -1t "$old_roots_dir"); do
                entry="$old_roots_dir/$name"
                [ -d "$entry" ] || continue
                idx=$((idx + 1))
                if [ "$idx" -le ${toString cfg.oldRootsKeepCount} ]; then
                  continue
                fi
                mtime_epoch="$(stat -c %Y "$entry")"
                if [ "$year" -lt ${toString cfg.minValidYear} ] || [ "$mtime_epoch" -lt "$cutoff_epoch" ]; then
                  delete_subvolume_recursively "$entry"
                fi
              done
            fi

            btrfs subvolume create "$mount_point/$root_subvol"
          '';
        };

        systemd.tmpfiles.rules = lib.mkIf hasPrivateStateDirs [
          "z /var/lib/private 0700 root root -"
          "z ${cfg.rootDir}/var/lib/private 0700 root root -"
        ];

        environment.persistence.${cfg.rootDir} = {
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
      };
    };
}
