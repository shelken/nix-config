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
          rmAsTrash = pkgs.writeShellScript "rm-as-trash" (
            "TRASH_BIN=${lib.escapeShellArg "${pkgs.darwin.trash}/bin/trash"}\n" + builtins.readFile ./rm.sh
          );
        in
        {
          home.packages = [ pkgs.darwin.trash ];
          home.shellAliases.rm = "${rmAsTrash}";
        }
      );
    };
}
