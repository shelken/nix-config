{ config, ... }:
let
  orbstack =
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
in
{
  flake.modules.darwin.homelab.imports = [ config.flake.modules.darwin.docker ];
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.docker ];

  flake.modules.darwin.docker =
    { mylib, ... }:
    {
      options.shelken.docker.imageGc.enable = mylib.mkBoolOpt false "是否定期清理 OrbStack 未使用的镜像";
      config = {
        homebrew.casks = [ "orbstack" ];
        home-manager.sharedModules = [ orbstack ];
      };
    };

  flake.modules.nixos.docker =
    { lib, options, ... }:
    {
      config = {
        virtualisation.docker = {
          enable = true;
          enableOnBoot = true;
        };
      }
      // lib.optionalAttrs (options ? shelken.impermanence) {
        shelken.impermanence.directories = [ "/var/lib/docker" ];
      };
    };

  flake.modules.homeManager.docker.programs.zsh.oh-my-zsh.plugins = [ "docker" ];
}
