{
  flake.modules.homeManager.ai =
    {
      pkgs,
      ...
    }:
    let
      jsonFormat = pkgs.formats.json { };
    in
    {
      shelken.dev.sandbox.files = {
        ".config/ponytail/config.json".source = jsonFormat.generate "ponytail-config.json" {
          defaultMode = "off";
          hideStatus = true;
          quietStartup = true;
        };

        ".config/shelken-ai/plugins.json".source = jsonFormat.generate "shelken-ai-plugins.json" {
          worktree = {
            root = "~/Code/worktrees";
          };
        };
      };
    };
}
