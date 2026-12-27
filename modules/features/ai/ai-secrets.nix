{
  flake.modules.homeManager.ai =
    {
      config,
      lib,
      ...
    }:
    {
      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = config.shelken.secrets.enable;
              message = "ai: 需要主机启用 secrets (shelken.secrets.enable = true)";
            }
          ];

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
      ];
    };
}
