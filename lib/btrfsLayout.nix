let
  rootSubvolume = "@root";
  persistSubvolume = "@persist";
  persistDir = "/persist";
  espLabel = "ESP";
  rootLabel = "nixos";
  mountOptions = [
    "compress=zstd"
    "noatime"
  ];
  subvolumes = {
    "${rootSubvolume}" = "/";
    "@home" = "/home";
    "@nix" = "/nix";
    "@log" = "/var/log";
    "${persistSubvolume}" = persistDir;
  };
in
{
  inherit
    rootSubvolume
    persistSubvolume
    persistDir
    espLabel
    rootLabel
    mountOptions
    subvolumes
    ;

  mkEspPartition =
    {
      size ? "1G",
      withLabel ? false,
    }:
    {
      type = "EF00";
      inherit size;
      content = {
        type = "filesystem";
        format = "vfat";
        mountpoint = "/boot";
        mountOptions = [ "umask=0077" ];
      }
      // (
        if withLabel then
          {
            extraArgs = [
              "-n"
              espLabel
            ];
          }
        else
          { }
      );
    }
    // (if withLabel then { label = espLabel; } else { });

  mkDiskoBtrfsRoot =
    {
      lib,
      size ? "100%",
      swapSize ? null,
      withLabel ? false,
      withBootSubvol ? false,
    }:
    {
      inherit size;
      content = {
        type = "btrfs";
        extraArgs = [
          "-f"
        ]
        ++ lib.optionals withLabel [
          "-L"
          rootLabel
        ];
        subvolumes =
          builtins.mapAttrs (_: mountpoint: {
            inherit mountpoint mountOptions;
          }) subvolumes
          // lib.optionalAttrs withBootSubvol {
            "@boot" = {
              mountpoint = "/boot";
              mountOptions = [ "noatime" ];
            };
          }
          // lib.optionalAttrs (swapSize != null) {
            "@swap" = {
              mountpoint = "/.swapvol";
              swap.swapfile.size = swapSize;
            };
          };
      };
    }
    // lib.optionalAttrs withLabel { label = rootLabel; };

  labelFileSystems =
    builtins.listToAttrs (
      map (name: {
        name = subvolumes.${name};
        value = {
          device = "/dev/disk/by-label/${rootLabel}";
          fsType = "btrfs";
          options = [ "subvol=${name}" ] ++ mountOptions;
        }
        // (if name == rootSubvolume then { autoResize = true; } else { })
        // (if name == persistSubvolume then { neededForBoot = true; } else { });
      }) (builtins.attrNames subvolumes)
    )
    // {
      "/boot" = {
        device = "/dev/disk/by-label/${espLabel}";
        fsType = "vfat";
        options = [ "umask=0077" ];
      };
    };
}
