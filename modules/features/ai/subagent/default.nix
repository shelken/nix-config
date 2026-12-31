{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.subagent ];

  flake.modules.homeManager.subagent =
    { config, mylib, ... }:
    {
      shelken.dev.ai.skills = [
        ./subagent-policy
        ./workflow-mode
      ];

      home.file = {
        ".local/bin/spawn-subagent" = {
          source = "${mylib.mkConfigLink config ./scripts}/spawn-subagent";
          force = true;
        };
        ".pi/agent-subagent/config.toml" = mylib.mkConfigFile config ./config.toml;
        ".pi/agent-subagent/agent-prompts" = mylib.mkConfigFile config ../agents/prompts;
        ".gemini/config/plugins/spawn-subagent" = mylib.mkConfigFile config ./agy-plugin;
      };

      shelken.dev.sandbox.hostCommands.spawn-subagent =
        "spawn-subagent 在宿主终端 (Herdr/Kitty) 编排子代理，沙箱内无法访问宿主终端 multiplexer";
    };
}
