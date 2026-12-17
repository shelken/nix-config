{
  pkgs,
  lib,
  agentSandbox,
  manifest,
  guest,
}:
let
  publishDir = manifest.statePaths.publishDir;
  devMiseTools = manifest.miseTools;
  devWritableRoots = manifest.writableRoots;

  miseToml = (pkgs.formats.toml { }).generate "sandbox-mise.toml" {
    tools = devMiseTools;
  };

  configEntries = manifest.declaredEntries;

  declaredPaths = pkgs.writeText "declared-paths" (
    lib.concatStringsSep "\n" (map (e: e.target) configEntries) + "\n"
  );

  writableRootsFile = pkgs.writeText "writable-roots" (
    lib.concatMapStrings (r: "${r}\n") (lib.unique (lib.sort lib.lessThan devWritableRoots))
  );

  treeEntries =
    map (e: {
      name = e.target;
      path = e.path;
    }) configEntries
    ++ [
      {
        name = "bin/mise";
        path = guest.miseBin;
      }
      {
        name = "mise.toml";
        path = miseToml;
      }
      {
        name = "guest-env.sh";
        path = guest.guestEnvSh;
      }
      {
        name = "declared-paths";
        path = declaredPaths;
      }
      {
        name = "writable-roots";
        path = writableRootsFile;
      }
      {
        name = "runtime/launcher.sh";
        path = agentSandbox.lib.guest.launcher;
      }
      {
        name = "runtime/plan.sh";
        path = agentSandbox.lib.guest.plan;
      }
      {
        name = "runtime/netns.sh";
        path = agentSandbox.lib.guest.netns;
      }
      {
        name = "runtime/registry.sh";
        path = agentSandbox.lib.guest.registry;
      }
      {
        name = "runtime/layout.sh";
        path = agentSandbox.lib.guest.layout;
      }
      {
        name = "runtime/guest-status.sh";
        path = agentSandbox.lib.guest.guestStatus;
      }
      {
        name = "runtime/sync-guest.sh";
        path = agentSandbox.lib.guest.syncGuest;
      }
      {
        name = "post-install.sh";
        path = guest.postInstallHook;
      }
    ];

  configTree =
    pkgs.runCommandLocal "sandbox-config"
      {
        passAsFile = [ "entries" ];
        entries = lib.concatMapStrings (e: "${e.name}\t${e.path}\n") treeEntries;
      }
      ''
        mkdir -p "$out"
        while IFS=$'\t' read -r target src; do
          [ -n "$target" ] || continue
          resolved=$(readlink -f "$src")
          case "$resolved" in
            /nix/store/*)
              if [ ! -e "$resolved" ]; then
                echo "sandbox-config: $target 指向不存在的 store 路径: $resolved" >&2
                exit 1
              fi
              ;;
            *)
              echo "sandbox-config: $target 解析到 /nix/store 之外: $resolved" >&2
              exit 1
              ;;
          esac
          dst="$out/$target"
          mkdir -p "$(dirname "$dst")"
          ln -s "$src" "$dst"
        done < "$entriesPath"
      '';

  publishScript = pkgs.writeShellScript "publish-sandbox-config" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils ]}:$PATH"

    cfg_root="''${1:-${publishDir}}"
    store_dir=${lib.escapeShellArg "${configTree}"}
    mkdir -p "$cfg_root"

    cur="$cfg_root/current"
    active=""
    if [ -L "$cur" ]; then
      active=$(readlink "$cur")
    fi

    if [ -n "$active" ] && [ "''${active#v}" != "$active" ] && [ -L "$cfg_root/$active" ] && [ "$(readlink "$cfg_root/$active")" = "$store_dir" ]; then
      touch -h "$cfg_root/$active"
      version="$active"
    else
      version="v$(date +%Y%m%d%H%M%S)-$$"
      ln -sfn "$store_dir" "$cfg_root/$version"
      cur_new="$cfg_root/current.new.$$"
      ln -sfn "$version" "$cur_new"
      mv -Tf "$cur_new" "$cur"
      active="$version"
    fi

    cutoff=$(( $(date +%s) - 7 * 24 * 60 * 60 ))
    shopt -s nullglob
    for entry in "$cfg_root"/v*; do
      name=$(basename "$entry")
      if [ "$name" = "$version" ] || [ "$name" = "$active" ]; then
        continue
      fi
      mtime=$(stat -c %Y "$entry" 2>/dev/null || echo "$cutoff")
      if [ "$mtime" -lt "$cutoff" ]; then
        if [ -L "$entry" ]; then
          rm -f "$entry"
        else
          rm -rf "$entry"
        fi
      fi
    done
  '';
in
{
  inherit configTree publishScript;
}
