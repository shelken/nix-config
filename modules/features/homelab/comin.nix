{ inputs, ... }:
{
  flake.modules.nixos.comin =
    {
      config,
      lib,
      options,
      mylib,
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
          default = 60;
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
                    name =
                      lib.optionalString cfg.testingBranch "testing-${config.networking.hostName}";
                    operation = "test";
                  };
                };
              }
            ];
          };

          systemd.services.comin = {
            after = [
              "network-online.target"
              "sops-install-secrets.service"
            ];
            wants = [ "network-online.target" ];
            environment = {
              GIT_TERMINAL_PROMPT = "0";
              GIT_CONFIG_COUNT = "2";
              GIT_CONFIG_KEY_0 = "credential.https://github.com.helper";
              GIT_CONFIG_VALUE_0 = "";
              GIT_CONFIG_KEY_1 = "credential.https://github.com.helper";
              # EXTERNAL: Nix 拉取 git+https flake 输入时调用系统 git 并透传 GIT_CONFIG_*；helper 只读 sops 解密文件，PAT 本体不进环境变量与 store
              GIT_CONFIG_VALUE_1 = ''!f() { [ "$1" = get ] && printf "username=x-access-token\npassword=%s\n" "$(cat ${config.sops.secrets.${patSecret}.path})"; }; f'';
            };
          };
        }

        (lib.optionalAttrs (options ? sops) {
          sops.secrets.${patSecret} = {
            sopsFile = mylib.mkSopsFile "comin.yaml";
            restartUnits = [ "comin.service" ];
          };
        })
      ];
    };
}
