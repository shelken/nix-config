{
  flake.modules.homeManager.ai =
    {
      config,
      lib,
      pkgs,
      inputs,
      mylib,
      osConfig,
      ...
    }:
    let
      sbVersion = (lib.importTOML "${inputs.agent-sandbox}/Cargo.toml").package.version;
      manifest = import ./_manifest.nix { inherit config lib mylib; };

      guest = import ./_guest.nix {
        nixpkgs = if pkgs.stdenv.hostPlatform.isDarwin then inputs.nixpkgs-darwin else inputs.nixpkgs;
        inherit
          pkgs
          lib
          manifest
          ;
        hostName = osConfig.networking.hostName;
      };

      sandboxConfig = import ./_config.nix {
        inherit
          pkgs
          lib
          manifest
          guest
          ;
      };

      host = import ./_host.nix {
        inherit
          pkgs
          lib
          manifest
          ;
        policyFile = ./sb.yaml;
        delegate = config.shelken.dev.sandbox.delegate;
        hostSecretFiles = lib.optionalAttrs config.shelken.secrets.enable {
          GITHUB_TOKEN = config.sops.secrets."github/cli-token".path;
        };
      };
    in
    {
      options.shelken.dev.sandbox.delegate = {
        defaultNode = lib.mkOption {
          type = lib.types.str;
          default = "yuuko";
          description = "默认远端执行节点（SSH 主机名）";
        };
        nodes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "yuuko" ];
          description = "sb nodes 查询的远端节点清单";
        };
        rootDir = lib.mkOption {
          type = lib.types.str;
          default = "${config.home.homeDirectory}/Code/.delegate";
          description = "节点上委派任务与仓库缓存根目录（须位于 mount_roots 内）";
        };
      };

      config = lib.mkMerge [
        {
          assertions = manifest.assertions ++ [
            {
              assertion = config.shelken.secrets.enable;
              message = "sandbox: 需要主机启用 secrets (shelken.secrets.enable = true)";
            }
          ];

          shelken.dev.ai.skills = [ "${inputs.agent-sandbox}/skills/sb-delegate" ];
          shelken.dev.sandbox.hostCommands = {
            sb = "sb 是宿主沙箱管理 CLI，沙箱内部无法嵌套管理沙箱 VM";
            just = "just hm / just sw 是宿主系统切换命令，沙箱内无法修改宿主系统配置";
          };
          shelken.dev.ai.sandboxInstructions = builtins.readFile ./AGENTS.sandbox.md;
          programs.mise.globalConfig.tools = {
            # renovate: datasource=github-releases depName=superradcompany/microsandbox
            microsandbox = "0.8.5";
            "github:shelken/agent-sandbox" = {
              version = sbVersion;
              minimum_release_age = "0h";
            };
          };

          home.sessionVariables = host.sessionVariables;
          xdg.configFile."sb/config.yaml".source = host.unifiedConfig;

          home.activation.sandboxSharedMiseDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            mkdir -p "${manifest.miseLayer.hostDir}/${manifest.miseLayer.dataSub}" "${manifest.miseLayer.hostDir}/${manifest.miseLayer.cacheSub}"
          '';

          home.activation.sandboxPublishConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            run ${sandboxConfig.publishScript}
          '';

          home.packages = host.packages;
        }
        (lib.mkIf config.shelken.secrets.enable {
          sops.secrets."github/cli-token" = { };
        })
      ];
    };
}
