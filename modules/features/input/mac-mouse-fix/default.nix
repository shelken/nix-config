{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.mac-mouse-fix ];

  flake.modules.darwin.mac-mouse-fix.homebrew.casks = [ "mac-mouse-fix" ];

  flake.modules.homeManager.mac-mouse-fix =
    { lib, pkgs, ... }:
    let
      settings = builtins.fromJSON (builtins.readFile ./settings.json);
      managedKeys = builtins.attrNames settings;
      mmf = pkgs.writeShellScriptBin "mmf" ''
        set -euo pipefail
        plist="$HOME/Library/Application Support/com.nuebling.mac-mouse-fix/config.plist"
        repo_file="$HOME/nix-config/modules/features/input/mac-mouse-fix/settings.json"
        jq_bin="${pkgs.jq}/bin/jq"
        read_plist() {
          /usr/bin/plutil -convert json -o - "$plist" | "$jq_bin" -S '{General, Pointer, Remaps, Scroll}'
        }
        case "''${1:-}" in
          pull)
            tmp="$(mktemp "$repo_file.XXXXXX")"
            if read_plist > "$tmp"; then
              chmod 644 "$tmp"
              mv "$tmp" "$repo_file"
            else
              rm -f "$tmp"
              exit 1
            fi
            ;;
          push)
            for key in ${lib.concatStringsSep " " managedKeys}; do
              value="$("$jq_bin" -c --arg k "$key" '.[$k]' "$repo_file")"
              /usr/bin/plutil -replace "$key" -json "$value" "$plist"
            done
            ;;
          diff)
            /usr/bin/diff -u <("$jq_bin" -S . "$repo_file") <(read_plist)
            ;;
          *)
            echo "usage: mmf <pull|push|diff>" >&2
            exit 1
            ;;
        esac
      '';
      activateMmf = pkgs.writeShellScriptBin "activate-mmf" ''
        if [ "''${1:-}" = "undo" ] || [ "''${1:-}" = "reset" ]; then
          defaults delete com.nuebling.mac-mouse-fix AppleLocale 2>/dev/null || true
          defaults delete com.nuebling.mac-mouse-fix.helper AppleLocale 2>/dev/null || true
        else
          defaults write com.nuebling.mac-mouse-fix AppleLocale -string "zh_CN"
          defaults write com.nuebling.mac-mouse-fix.helper AppleLocale -string "zh_CN"
        fi
        killall "Mac Mouse Fix" 2>/dev/null || true
        killall "Mac Mouse Fix Helper" 2>/dev/null || true
        open -a "Mac Mouse Fix" 2>/dev/null || true
      '';
    in
    {
      home.packages = [
        mmf
        activateMmf
        (pkgs.writeShellScriptBin "reset-mmf-trial" ''
          exec activate-mmf "$@"
        '')
      ];

      home.activation.macMouseFixSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        file="$HOME/Library/Application Support/com.nuebling.mac-mouse-fix/config.plist"
        if [ -f "$file" ]; then
          ${lib.concatStringsSep "\n" (
            lib.mapAttrsToList (
              key: value:
              "run /usr/bin/plutil -replace ${key} -json ${lib.escapeShellArg (builtins.toJSON value)} \"$file\""
            ) settings
          )}
        fi
      '';
    };
}
