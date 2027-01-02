{ config, ... }:
{
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.secrets ];
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.secrets-cli ];
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.secrets ];

  flake.modules.darwin.secrets =
    {
      lib,
      config,
      pkgs,
      ...
    }:
    {
      options.shelken.secrets.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether or not this host holds age secrets";
      };

      config.environment.systemPackages = lib.mkIf config.shelken.secrets.enable [
        pkgs._1password-cli
      ];
    };

  flake.modules.nixos.secrets =
    { lib, ... }:
    {
      options.shelken.secrets.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether or not this host holds age secrets";
      };
    };

  flake.modules.homeManager.secrets =
    {
      config,
      lib,
      pkgs,
      inputs,
      osConfig,
      ...
    }:
    let
      inherit (lib) mkIf;
      cfg = config.shelken.secrets;

      invalidOpRefs = lib.filterAttrs (_: ref: !lib.hasPrefix "Agent/" ref) cfg.opEnv;
      wrapperSet = lib.genAttrs wrapperNames (_: true);
      invalidWrapperEnvNames = builtins.filter (name: !(wrapperSet ? ${name})) (
        builtins.attrNames cfg.wrapperEnv
      );
      invalidWrapperEnvKeys = lib.concatMap (
        name:
        map (k: "${name}.${k}") (
          lib.filter (k: builtins.match "[A-Za-z_][A-Za-z0-9_]*" k == null) (
            builtins.attrNames cfg.wrapperEnv.${name}
          )
        )
      ) (builtins.attrNames cfg.wrapperEnv);

      opEnvBase = pkgs.writeText "op-secrets.env" (
        lib.concatStringsSep "\n" (lib.mapAttrsToList (var: ref: "${var}=op://${ref}/credential") cfg.opEnv)
        + "\n"
      );

      opTokenFile = "${config.sops.defaultSymlinkPath}/op/service-account-token";

      # -f：不读启动文件。调用者环境里没有 __NIX_DARWIN_SET_ENVIRONMENT_DONE 时（hc 守护进程启动的子代理），
      # /etc/zshenv 会把 PATH 重置成系统默认，mise 装的目标命令就找不到了
      secRun = pkgs.writeScriptBin "sec-run" ''
        #!${pkgs.zsh}/bin/zsh -f
        SEC_RUN_BASE=${opEnvBase}
        SEC_RUN_TOKEN_FILE=${opTokenFile}
        ${builtins.readFile ./sec-run.zsh}
      '';

      wrapperDir = "${config.home.homeDirectory}/.local/share/sec-wrappers";

      wrapperNames = lib.unique cfg.wrappers;

      wrapperEnvDir = pkgs.runCommand "sec-wrapper-env" { } ''
        mkdir -p "$out"
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            name: vars:
            let
              content =
                lib.concatStringsSep "\n" (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") vars)
                + "\n";
            in
            "printf %s ${lib.escapeShellArg content} > \"$out/\"${lib.escapeShellArg name}"
          ) (lib.filterAttrs (_: vars: vars != { }) cfg.wrapperEnv)
        )}
      '';

      secWrapper = pkgs.writeScript "sec-wrapper" ''
        #!${pkgs.zsh}/bin/zsh -f
        SEC_WRAPPER_DIR=${lib.escapeShellArg wrapperDir}
        SEC_WRAPPER_ENV_DIR=${lib.escapeShellArg wrapperEnvDir}
        SEC_RUN_BIN=${lib.escapeShellArg "${secRun}/bin/sec-run"}
        ${builtins.readFile ./sec-wrapper.zsh}
      '';

      secWrappers = pkgs.runCommand "sec-wrappers" { } ''
        mkdir -p "$out"
        ${lib.concatMapStringsSep "\n" (
          name: "ln -s ${secWrapper} \"$out/\"${lib.escapeShellArg name}"
        ) wrapperNames}
      '';

    in
    {
      imports = [
        inputs.sops-nix.homeManagerModules.sops
      ];
      options.shelken.secrets = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = osConfig.shelken.secrets.enable;
          readOnly = true;
          description = "主机是否持有 age 密钥（来自 osConfig.shelken.secrets.enable）";
        };
        wrappers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "经 sec-run 包装并前置到 PATH 的命令名列表";
        };
        wrapperEnv = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
          default = { };
          description = "按命令名在 sec-wrapper 内导出的环境变量映射，嵌套调用同样生效";
        };
        opEnv = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "经 sec-run 从 1Password Agent vault 注入的环境变量映射（KEY = \"Agent/ITEM\"）";
        };
      };
      config = mkIf cfg.enable {
        assertions = [
          {
            assertion = invalidOpRefs == { };
            message = "shelken.secrets.opEnv 条目必须位于 Agent vault：${toString (builtins.attrNames invalidOpRefs)}";
          }
          {
            assertion = invalidWrapperEnvNames == [ ];
            message = "shelken.secrets.wrapperEnv 引用了未在 wrappers 中声明的命令：${toString invalidWrapperEnvNames}";
          }
          {
            assertion = invalidWrapperEnvKeys == [ ];
            message = "shelken.secrets.wrapperEnv 存在非法环境变量名：${toString invalidWrapperEnvKeys}";
          }
        ];

        sops.age.keyFile = "${config.home.homeDirectory}/.config/sops/age/keys.txt";
        home.sessionVariables.SOPS_AGE_KEY_FILE = config.sops.age.keyFile;

        home.packages = [
          pkgs.gopass
          secRun
        ];

        home.file = mkIf (wrapperNames != [ ]) {
          ".local/share/sec-wrappers".source = secWrappers;
        };

        programs.mise.globalConfig.env._.path = mkIf (wrapperNames != [ ] && config.programs.mise.enable) [
          wrapperDir
        ];

        programs.zsh.envExtra = mkIf (wrapperNames != [ ] && config.programs.zsh.enable) (
          lib.mkAfter ''
            path=("${wrapperDir}" ''${path:#"${wrapperDir}"})
          ''
        );

        programs.bash.bashrcExtra = mkIf (wrapperNames != [ ] && config.programs.bash.enable) (
          lib.mkAfter ''
            case ":$PATH:" in
              *:"${wrapperDir}":*) ;;
              *) export PATH="${wrapperDir}:$PATH" ;;
            esac
          ''
        );
      };
    };

  flake.modules.homeManager.secrets-cli =
    { pkgs, ... }:
    {
      home.packages = with pkgs; [
        age
        sops
        ssh-to-age
      ];
    };
}
