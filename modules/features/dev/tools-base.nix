{ config, ... }:
{
  flake.modules.darwin.dev-base.imports = [ config.flake.modules.darwin.tools-base ];
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.tools-search ];
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.tools-workstation ];

  flake.modules.homeManager.tools-base.shelken.dev.tools = {
    python3 = { };
    uv = { };
  };

  flake.modules.homeManager.tools-search.shelken.dev.tools = {
    rg.package = "ripgrep";
    fd = { };
    jq = { };
  };

  flake.modules.homeManager.tools-workstation = {
    home.sessionVariables.GRYPE_DB_AUTO_UPDATE = "false";
    shelken.dev.tools = {
      prek = { };
      mermaid-lint.mise = {
        name = "npm:@mermaid-lint/cli";
        # renovate: datasource=npm depName=@mermaid-lint/cli
        version = "0.86.0";
      };
    };
  };
}
