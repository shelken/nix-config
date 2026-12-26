{ config, ... }:
{
  flake.modules.darwin.dev-base.imports = [ config.flake.modules.darwin.tools-base ];
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.tools-search ];
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.tools-workstation ];

  flake.modules.homeManager.tools-base.shelken.dev.tools = {
    node.package = "nodejs";
    python3 = { };
    uv = { };
  };

  flake.modules.homeManager.tools-search.shelken.dev.tools = {
    rg.package = "ripgrep";
    fd = { };
    jq = { };
  };

  flake.modules.homeManager.tools-workstation.shelken.dev.tools = {
    prek = { };
  };
}
