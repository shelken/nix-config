{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ai ];

  flake.modules.homeManager.ai =
    {
      config,
      lib,
      mylib,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.dev.ai;

      agentsTargets = [
        {
          targetPath = ".claude";
          fileName = "CLAUDE.md";
        }
        {
          targetPath = ".gemini";
          fileName = "GEMINI.md";
        }
        {
          targetPath = ".codex";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".config/opencode";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".factory";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".pi/agent";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".omp/agent";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".dsh";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".config/zed";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".grok";
          fileName = "AGENTS.md";
        }
        {
          targetPath = ".workbuddy";
          fileName = "SOUL.md";
        }
      ];

      agentsLinks = builtins.listToAttrs (
        map (target: {
          name = "${target.targetPath}/${target.fileName}";
          value = mylib.mkConfigFile config ./_agents.md;
        }) agentsTargets
      );

      ownedBy = dir: lib.filterAttrs (name: _: lib.hasPrefix "${dir}/" name) agentsLinks;
    in
    {
      options.shelken.dev.ai.sandboxInstructions = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          追加在沙箱内 omp、pi 的 AGENTS.md 末尾的说明，宿主上的 AGENTS.md 不受影响。
          多个模块写入时按行合并；为空时沙箱沿用宿主同一份文件。
        '';
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = config.shelken.secrets.enable;
              message = "ai: 需要主机启用 secrets (shelken.secrets.enable = true)";
            }
          ];
          home.file = agentsLinks;
          shelken.dev.tools.omp.files = ownedBy ".omp";
          shelken.dev.tools.pi.files = ownedBy ".pi";
          # EXTERNAL: sec-run 使用的 1Password service account 只能读取 Agent vault
          shelken.secrets.opEnv = {
            BRAVE_API_KEY = "Agent/BRAVE_API_KEY";
            BRAVE_SEARCH_API_KEY = "Agent/BRAVE_SEARCH_API_KEY";
            CONTEXT_API_KEY = "Agent/CONTEXT_API_KEY";
            CPA_PI_API_KEY = "Agent/CPA_PI_API_KEY";
            MAGPIE_API_KEY = "Agent/MAGPIE_API_KEY";
            CPA_TOKEN = "Agent/CPA_TOKEN";
            DEEPSEEK_API_KEY = "Agent/DEEPSEEK_API_KEY";
            EXA_API_KEY = "Agent/EXA_API_KEY";
            FIRECRAWL_API_KEY = "Agent/FIRECRAWL_API_KEY";
            MODELSCOPE_API_KEY = "Agent/MODELSCOPE_API_KEY";
            MODELSCOPE_API_TOKEN = "Agent/MODELSCOPE_API_TOKEN";
            OMLX_API_KEY = "Agent/OMLX_API_KEY";
          };
        }
        (lib.mkIf config.shelken.secrets.enable {
          sops.secrets."op/service-account-token" = { };
        })
        {
          shelken.dev.tools = lib.mkIf (cfg.sandboxInstructions != "") (
            let
              sandboxAgents = pkgs.writeText "AGENTS.sandbox.md" (
                builtins.readFile ./_agents.md + "\n" + cfg.sandboxInstructions
              );
            in
            {
              omp.sandboxFiles.".omp/agent/AGENTS.md" = sandboxAgents;
              pi.sandboxFiles.".pi/agent/AGENTS.md" = sandboxAgents;
            }
          );
        }
      ];
    };
}
