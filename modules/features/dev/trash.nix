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
      config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        home.packages = [ pkgs.darwin.trash ];
        home.shellAliases.rm = "trash";
      };
    };
}
