{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.nh ];

  flake.modules.homeManager.nh =
    { pkgs, ... }:
    {
      home.packages = [ pkgs.nh ];
    };
}
