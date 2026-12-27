{
  flake.modules.homeManager.ai.shelken.dev.tools = {
    ast-grep = { };
    ctx7.mise = {
      name = "npm:ctx7";
      # renovate: datasource=npm depName=ctx7
      version = "0.13.8";
    };
    deepwiki.mise = {
      name = "npm:@seflless/deepwiki";
      # renovate: datasource=npm depName=@seflless/deepwiki
      version = "0.1.8";
      allow_low_downloads = true;
    };
  };
}
