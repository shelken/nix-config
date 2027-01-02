{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.idea ];

  flake.modules.darwin.idea.homebrew.casks = [ "intellij-idea" ];

  flake.modules.homeManager.idea =
    { pkgs, ... }:
    {
      home.packages = [
        (pkgs.writeShellScriptBin "idea" ''
          exec open -a "IntelliJ IDEA" "''${1:-.}"
        '')
      ];
    };
}
