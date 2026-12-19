{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.docker ];

  flake.modules.darwin.docker =
    { lib, ... }:
    {
      imports = [ config.flake.modules.darwin.orbstack ];
      options.shelken.docker.imageGc.enable = lib.mkEnableOption "定期清理 OrbStack 未使用的镜像";
      config.homebrew.casks = [ "orbstack" ];
    };

  flake.modules.nixos.docker.virtualisation.docker = {
    enable = true;
    enableOnBoot = true;
  };

  flake.modules.homeManager.docker.programs.zsh.oh-my-zsh.plugins = [ "docker" ];

  flake.modules.homeManager.orbstack =
    { lib, osConfig, ... }:
    {
      programs.bash.profileExtra = ''
        source ~/.orbstack/shell/init.bash 2>/dev/null || true
      '';
      programs.zsh.profileExtra = ''
        source ~/.orbstack/shell/init.zsh 2>/dev/null || true
      '';

      shelken.tasks.orbstack-image-gc = lib.mkIf osConfig.shelken.docker.imageGc.enable {
        when = "4:30";
        weekday = [ 0 ];
        script = ''
          exec /usr/local/bin/docker --context orbstack image prune -af --filter until=336h
        '';
      };
    };
}
