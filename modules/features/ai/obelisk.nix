{ config, inputs, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.obelisk ];

  flake.modules.homeManager.obelisk =
    { pkgs, ... }:
    let
      jsonFormat = pkgs.formats.json { };
    in
    {
      programs.mise.globalConfig.tools = {
        # renovate: datasource=npm depName=@obelisk-apps/cli
        "npm:@obelisk-apps/cli" = "1.0.0-rc.1";
      };

      shelken.dev.ai.skills = [ "${inputs.obelisk-skill}/skills/obelisk" ];

      home.file.".obelisk/settings.json".source = jsonFormat.generate "obelisk-settings.json" {
        sessionStorageMode = "self-contained";
      };
    };
}
