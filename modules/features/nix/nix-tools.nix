{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.nix-tools ];

  flake.modules.homeManager.nix-tools =
    { lib, pkgs, ... }:
    {
      home.packages =
        with pkgs;
        [
          nix-melt
          nix-tree
          nix-output-monitor
        ]
        ++ lib.optionals stdenv.hostPlatform.isDarwin [
          nix-search-tv
        ];
      home.shellAliases = lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
        ns = "nix-search-tv print | fzf --preview 'nix-search-tv preview {}' --scheme history";
      };
    };
}
