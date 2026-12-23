{ inputs, ... }:
{
  flake.modules.nixos.comin =
    {
      config,
      lib,
      options,
      pkgs,
      mylib,
      ...
    }:
    let
      cfg = config.shelken.comin;
      patSecret = "comin/github-pat";
      # EXTERNAL: systemd 解析 Environment= 时展开 % specifier，内联 printf %s 会被改写，故 helper 抽为独立脚本、环境变量只引用其 store 路径
      credentialHelper = pkgs.writeShellScript "comin-github-credential" ''
        if [ "$1" = get ]; then
          printf "username=x-access-token\npassword=%s\n" "$(${pkgs.coreutils}/bin/cat ${
            config.sops.secrets.${patSecret}.path
          })"
        fi
      '';
    in
    {
      imports = [ inputs.comin.nixosModules.comin ];

      options.shelken.comin = {
        pollInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 300;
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
        buildRetryTimer = lib.mkOption {
          type = lib.types.ints.positive;
          default = 900;
          description = "构建失败后再次重试的间隔秒数";
        };
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = options ? sops;
              message = "comin: 必须导入 self.modules.nixos.sops 以解密拉取私有 secrets 仓库所需的 PAT";
            }
          ];

          services.comin = {
            enable = true;
            inherit (cfg) buildAttemptsLimit buildRetryTimer;
            exporter.listen_address = "127.0.0.1";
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
            # EXTERNAL: Nix 拉取 git+https flake 输入时 exec 系统 git，上游 comin 模块的 path 只含 nix 与 ssh
            path = [ pkgs.git ];
          };
        }

        (lib.optionalAttrs (options ? sops) {
          # EXTERNAL: Nix 拉取 git+https flake 输入时调用系统 git 并透传 GIT_CONFIG_*；helper 只读 sops 解密文件，PAT 本体不进环境变量与 store
          systemd.services.comin.environment = {
            GIT_TERMINAL_PROMPT = "0";
            GIT_CONFIG_COUNT = "2";
            GIT_CONFIG_KEY_0 = "credential.https://github.com.helper";
            GIT_CONFIG_VALUE_0 = "";
            GIT_CONFIG_KEY_1 = "credential.https://github.com.helper";
            GIT_CONFIG_VALUE_1 = "!${credentialHelper}";
          };

          sops.secrets.${patSecret} = {
            sopsFile = mylib.mkSopsFile "comin.yaml";
            restartUnits = [ "comin.service" ];
          };
        })
      ];
    };
}
