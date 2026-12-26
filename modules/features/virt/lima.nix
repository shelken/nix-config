{ config, ... }:
{
  flake.modules.darwin.homelab.imports = [ config.flake.modules.darwin.lima ];
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.lima ];

  flake.modules.darwin.lima.homebrew.brews = [ "lima" ];
}
