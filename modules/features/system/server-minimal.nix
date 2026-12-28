{ config, ... }:
{
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.server-minimal ];

  flake.modules.nixos.server-minimal =
    { modulesPath, ... }:
    {
      imports = [ "${modulesPath}/profiles/minimal.nix" ];

      # EXTERNAL: NixOS flake 默认把整份 nixpkgs 源码钉进 registry 与 NIX_PATH（约 200 MiB），服务器由 deploy-rs 推送无需本机 pin
      nixpkgs.flake = {
        setFlakeRegistry = false;
        setNixPath = false;
      };
      system.disableInstallerTools = true;
      system.tools.nixos-version.enable = true;
      systemd.oomd.enable = false;
    };

  flake.modules.homeManager.server-minimal = {
    programs.man.enable = false;
    manual.manpages.enable = false;
    xdg.mime.enable = false;
  };
}
