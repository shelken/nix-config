{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ansible ];

  flake.modules.homeManager.ansible =
    { pkgs, ... }:
    {
      home.packages = with pkgs; [
        ansible
        ansible-lint
        sshpass
      ];
    };
}
