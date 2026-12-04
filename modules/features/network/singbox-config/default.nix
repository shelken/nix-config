{
  config,
  ...
}:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.singbox-config ];

  flake.modules.homeManager.singbox-config =
    {
      pkgs,
      secretVars,
      ...
    }:
    let
      script = pkgs.writeShellApplication {
        name = "singbox-config";
        runtimeInputs = [
          pkgs.coreutils
          pkgs._1password-cli
        ];
        runtimeEnv = {
          TEMPLATES_DIR = "${./templates}";
          MAIN_DOMAIN = secretVars.mainDomain;
        };
        text = builtins.readFile ./singbox-config.sh;
      };
    in
    {
      programs.mise.globalConfig.tools = {
        "github:shelken/proxy" = {
          version = "latest";
          matching = "sbtools";
          minimum_release_age = "0h";
        };
      };

      home.packages = [ script ];
    };
}
