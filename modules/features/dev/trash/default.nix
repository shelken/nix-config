{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.trash ];

  flake.modules.homeManager.trash =
    {
      pkgs,
      lib,
      ...
    }:
    {
      config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (
        let
          rmAsTrash = pkgs.writeShellScriptBin "rm" (
            "TRASH_BIN=${lib.escapeShellArg "${pkgs.darwin.trash}/bin/trash"}\n" + builtins.readFile ./rm.sh
          );
        in
        {
          home.packages = [
            pkgs.darwin.trash
            rmAsTrash
          ];

          programs.direnv.stdlib = ''
            for _fn in use_flake use_nix; do
              if declare -f "$_fn" >/dev/null 2>&1 && ! declare -f "_orig_$_fn" >/dev/null 2>&1; then
                eval "_orig_$_fn() $(declare -f "$_fn" | sed '1d')"
                eval "$_fn() { _orig_$_fn \"\$@\" && PATH_add \"${rmAsTrash}/bin\"; }"
              fi
            done
          '';
        }
      );
    };
}
