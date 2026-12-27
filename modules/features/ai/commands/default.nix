{
  flake.modules.homeManager.ai =
    { config, mylib, ... }:
    let
      promptsDir = mylib.mkConfigFile config ./prompts;
    in
    {
      shelken.dev.sandbox.files = {
        ".agents/commands" = promptsDir;
        ".pi/agent/prompts" = promptsDir;
      };
    };
}
