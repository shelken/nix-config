{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.net-tools ];

  flake.modules.homeManager.net-tools =
    { pkgs, ... }:
    {
      home.packages = [ pkgs.q ];
    };
}
