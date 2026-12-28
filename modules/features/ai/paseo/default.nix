{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.paseo ];

  flake.modules.darwin.paseo.homebrew.casks = [ "paseo" ];

  flake.modules.homeManager.paseo =
    {
      config,
      mylib,
      pkgs,
      ...
    }:
    let
      pluginNames = [
        "paseo-worktree-path"
        "paseo-context-badge"
        "paseo-co-authored-by"
      ];
      pluginFiles = builtins.listToAttrs (
        map (name: {
          name = ".paseo/plugins/${name}";
          value = mylib.mkConfigFile config (./plugins + "/${name}");
        }) pluginNames
      );
      paseoReloadPlugins = pkgs.writeShellApplication {
        name = "paseo-reload-plugins";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          ids=$(paseo plugin ls --json | jq -r '.[] | select(.enabled == true) | .id')
          if [ -z "$ids" ]; then
            echo "No enabled Paseo plugins found."
            exit 0
          fi
          while IFS= read -r id; do
            echo "Reloading $id..."
            paseo plugin reload "$id"
          done <<< "$ids"
        '';
      };
    in
    {
      home.packages = [ paseoReloadPlugins ];
      home.file = {
        ".paseo/config.json" = mylib.mkConfigFile config ./config.json;
      }
      // pluginFiles;
      home.shellAliases.paseo-app = "sec-run open -a Paseo";
      shelken.tinycast.commands = [
        {
          name = "Paseo (sec-run)";
          command = "${config.home.profileDirectory}/bin/sec-run open -a Paseo";
          iconSymbol = "terminal";
        }
      ];
    };
}
