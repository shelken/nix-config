{
  flake.modules.homeManager.ai =
    {
      config,
      mylib,
      ...
    }:
    {
      home.file.".paseo/config.json" = mylib.mkConfigFile config ./config.json;
      home.file.".paseo/plugins/shelken-paseo" = mylib.mkConfigFile config ./plugins/shelken-paseo;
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
