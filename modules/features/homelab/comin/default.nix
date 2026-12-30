{ config, inputs, ... }:
{
  flake.modules.nixos.k8s.imports = [ config.flake.modules.nixos.comin ];

  flake.modules.nixos.comin =
    {
      config,
      lib,
      options,
      mylib,
      myvars,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.comin;
      patSecret = "comin/github-pat";
    in
    {
      imports = [ inputs.comin.nixosModules.comin ];

      options.shelken.comin = {
        pollInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1800;
          description = "轮询配置仓库的间隔秒数";
        };
        testingBranch = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "是否跟随 testing-<hostname> 分支做单机预部署，关闭后只跟随 main";
        };
        buildAttemptsLimit = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 3;
          description = "同一 commit 构建失败的最大重试次数，0 表示无限重试";
        };
        buildDelay = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 0;
          description = "eval 完成后延迟多少秒才开始 build，0 表示不延迟；同构机群中跟随机用它等先驱机把自编译链产物传进 niks3";
        };
        buildRetryTimer = lib.mkOption {
          type = lib.types.ints.positive;
          default = 900;
          description = "构建失败后再次重试的间隔秒数";
        };
        exporterListenAddress = lib.mkOption {
          type = lib.types.str;
          default =
            (myvars.networking.hostAddress.${config.networking.hostName} or { address = "127.0.0.1"; }).address;
          description = "Prometheus exporter 监听地址；仅对私网或隧道接口开放，避免暴露至公网";
        };
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = options ? sops;
              message = "comin: 必须导入 self.modules.nixos.sops 以解密拉取私有 secrets 仓库所需的 PAT";
            }
            {
              assertion =
                !builtins.elem cfg.exporterListenAddress [
                  ""
                  "0.0.0.0"
                  "::"
                ];
              message = "comin: exporterListenAddress 不得为空串或通配地址（comin 会将空串归一化为 0.0.0.0 并暴露至公网）";
            }
          ];

          services.comin = {
            enable = true;
            inherit (cfg) buildAttemptsLimit buildRetryTimer;
            exporter.listen_address = cfg.exporterListenAddress;
            buildConfirmer = lib.mkIf (cfg.buildDelay > 0) {
              mode = "auto";
              autoconfirm_duration = cfg.buildDelay;
            };
            remotes = [
              {
                name = "origin";
                url = "https://github.com/shelken/nix-config.git";
                poller.period = cfg.pollInterval;
                branches = {
                  main = {
                    name = "main";
                    operation = "switch";
                  };
                  testing = {
                    # EXTERNAL: comin 以空分支名表示禁用 testing 分支
                    name = lib.optionalString cfg.testingBranch "testing-${config.networking.hostName}";
                    operation = "test";
                  };
                };
              }
            ];
          };

          systemd.services.comin = {
            # EXTERNAL: sops-nix 仅在 useSystemdActivation 时定义 sops-install-secrets.service，否则靠 activationScript 在 multi-user.target 前解密
            after = [
              "network-online.target"
            ]
            ++ lib.optionals (options ? sops && config.sops.useSystemdActivation) [
              "sops-install-secrets.service"
            ];
            wants = [ "network-online.target" ];
            # EXTERNAL: flake 仍有 git+https 静态输入（ADR 0006），comin 主机 eval 引用到时 nix 需 exec git 拉取，service PATH 默认不含 git
            path = [ pkgs.git ];
            serviceConfig.Nice = 19;
          };
        }

        (lib.optionalAttrs (options ? sops) {
          # EXTERNAL: github: fetcher 拉私有 secrets 输入时由 nix 本体用 access-tokens 鉴权，不再 exec git；PAT 经 sops 模板生成独立文件，nix.conf 只 !include 其路径，PAT 不进 store 与环境变量
          nix.extraOptions = lib.mkAfter "!include ${config.sops.templates."nix-access-tokens.conf".path}";

          sops.templates."nix-access-tokens.conf" = {
            content = "extra-access-tokens = github.com=${config.sops.placeholder.${patSecret}}\n";
            restartUnits = [ "comin.service" ];
          };

          sops.secrets.${patSecret} = {
            sopsFile = mylib.mkSopsFile "comin.yaml";
          };
        })

        {
          shelken.impermanence.directories = [
            "/var/lib/comin"
            "/root/.cache/nix"
          ];
          nix.gc = {
            dates = "daily";
            options = "--delete-older-than 3d";
          };
        }
      ];
    };
}
