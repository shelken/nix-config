{
  flake.modules.homeManager.ai =
    {
      lib,
      pkgs,
      ...
    }:
    let
      subCfg = builtins.fromTOML (builtins.readFile ../subagent/config.toml);

      ompBundledAgents = [
        "task"
        "scout"
        "sonic"
        "reviewer"
        "security-reviewer"
        "seance"
      ];

      promptDir = ./prompts;

      agents = lib.mapAttrs (
        name: a:
        let
          runner = a.runner or "pi";
          promptPath = promptDir + "/${a.prompt}.md";
        in
        assert lib.assertMsg (runner == "pi" || runner == "agy") "agent '${name}' 的 runner 必须是 pi 或 agy";
        assert lib.assertMsg (
          runner != "pi" || a.model == "@${name}"
        ) "agent '${name}' 的 model 必须是同名 '@${name}'，当前为 '${a.model}'";
        assert lib.assertMsg (subCfg.tool_sets ? ${a.tools}) "agent '${name}' 引用了不存在的 tool_sets.${a.tools}";
        assert lib.assertMsg (builtins.pathExists promptPath)
          "agent '${name}' 引用的 prompt '${a.prompt}.md' 不存在";
        a
        // {
          inherit runner promptPath;
          toolSet = subCfg.tool_sets.${a.tools};
        }
      ) subCfg.agents;

      # description 用 JSON 字符串输出（合法的 YAML 双引号串）：值里的 ": " 否则会让 YAML 解析失败。
      mkPiAgent = name: a: {
        name = "${name}.md";
        path = pkgs.writeText "${name}.md" (
          lib.concatStringsSep "\n" (
            [
              "---"
              "description: ${builtins.toJSON a.description}"
            ]
            ++ lib.optionals (a.runner == "pi") [ "role: ${lib.removePrefix "@" a.model}" ]
            ++ lib.optionals (a.runner == "agy") (
              [
                "runner: agy"
                "model: ${a.model}"
              ]
              ++ lib.optional (a ? thinking) "thinking: ${a.thinking}"
            )
            ++ [
              "tools: ${a.toolSet.pi}"
              "---"
              ""
              (builtins.readFile a.promptPath)
            ]
          )
          + "\n"
        );
      };

      piAgentsDir = pkgs.linkFarm "pi-agents" (lib.mapAttrsToList mkPiAgent agents);

      mkOmpAgent = name: a: {
        name = "${name}.md";
        path = pkgs.writeText "${name}.md" (
          lib.concatStringsSep "\n" (
            [
              "---"
              "name: ${name}"
              "description: ${a.description}"
              "tools: ${a.toolSet.omp}"
            ]
            ++ lib.optional (a ? omp_spawns) "spawns: ${a.omp_spawns}"
            ++ [ "model: ${a.model}" ]
            ++ lib.optional (a ? omp_output_schema) (
              lib.removeSuffix "\n" (builtins.readFile (./. + "/${a.omp_output_schema}"))
            )
            ++ [
              "---"
              ""
              (builtins.readFile a.promptPath)
            ]
          )
          + "\n"
        );
      };

      ompAgents = builtins.removeAttrs (lib.filterAttrs (
        _: a: a.runner != "agy"
      ) agents) ompBundledAgents;
      ompAgentsDir = pkgs.linkFarm "omp-agents" (lib.mapAttrsToList mkOmpAgent ompAgents);
    in
    {
      config = {
        shelken.dev.tools.omp.files.".omp/agent/agents".source = ompAgentsDir;
        shelken.dev.tools.pi.files.".pi/agent/agents" = {
          source = piAgentsDir;
          force = true;
        };
      };
    };
}
