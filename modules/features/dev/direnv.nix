{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.direnv ];

  flake.modules.homeManager.direnv =
    { config, ... }:
    {
      programs.direnv = {
        enable = true;
        nix-direnv.enable = true;
        enableZshIntegration = config.programs.zsh.enable;
        enableBashIntegration = config.programs.bash.enable;
        config = {
          global = {
            hide_env_diff = true;
          };
        };
      };
    };
}
