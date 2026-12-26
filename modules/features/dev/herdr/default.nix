{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.herdr ];

  flake.modules.darwin.herdr.homebrew = {
    casks = [
      "herdr-app"
    ];
  };

  flake.modules.homeManager.herdr =
    {
      config,
      lib,
      mylib,
      ...
    }:
    {
      xdg.configFile."herdr-app/settings.json" = mylib.mkConfigFile config ./herdr-app/settings.json;

      home.file.".herdr/worktrees".source =
        config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/Code/worktrees";
      home.activation.herdrWorktrees = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p "$HOME/Code/worktrees"
      '';
    };
}
