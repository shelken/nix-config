{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.trash ];

  flake.modules.homeManager.trash =
    {
      config,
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
          rmBin = "${rmAsTrash}/bin/rm";
          bashEnv = pkgs.writeText "rm-as-trash-bash-env.sh" ''
            if [ -n "''${BASH_EXECUTION_STRING:-}" ] && [ -z "''${NIX_BUILD_TOP:-}" ]; then
              case "$BASH_EXECUTION_STRING" in
                *"' stdlib)\" && __main__ "*) ;;
                *) rm() { ${rmBin} "$@"; } ;;
              esac
            fi
          '';
        in
        {
          home.packages = [ pkgs.darwin.trash ];
          home.shellAliases.rm = rmBin;
          home.sessionVariables.BASH_ENV = "${bashEnv}";

          programs.zsh.envExtra = lib.mkIf config.programs.zsh.enable ''
            if [[ ! -o interactive && -n "''${ZSH_EXECUTION_STRING:-}" && -z "''${NIX_BUILD_TOP:-}" ]]; then
              rm() { ${rmBin} "$@"; }
            fi
          '';
        }
      );
    };
}
