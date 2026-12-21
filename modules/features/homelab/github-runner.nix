{ ... }:
let
  hmSops =
    { lib, osConfig, ... }:
    let
      cfg = osConfig.shelken.githubRunner;
    in
    {
      sops.secrets = lib.mkIf cfg.enable {
        ${cfg.tokenSecret} = { };
      };
    };
in
{
  flake.modules.darwin.github-runner =
    {
      config,
      lib,
      mylib,
      myvars,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.githubRunner;
      user = "_github-runner";
      uid = 533;
      home = "/private/var/lib/github-runner";
      cacheRoot = "${cfg.dataDir}/cache";
      trafficLogPath = "${home}/traffic.jsonl";
      proxyUrl = "http://127.0.0.1:${toString cfg.trafficLog.port}";
      tokenFile = config.home-manager.users.${myvars.username}.sops.secrets.${cfg.tokenSecret}.path;

      gostConfig = pkgs.writeText "github-runner-proxy.json" (
        builtins.toJSON {
          log = {
            level = "info";
            format = "json";
            output = trafficLogPath;
            rotation = {
              maxSize = 50;
              maxAge = 30;
              maxBackups = 5;
              localTime = true;
              compress = true;
            };
          };
          services = [
            {
              name = "runner-http";
              addr = "127.0.0.1:${toString cfg.trafficLog.port}";
              listener.type = "tcp";
              handler.type = "http";
            }
          ];
        }
      );

      basePackages = with pkgs; [
        bash
        coreutils
        gh
        git
        gnutar
        gzip
        jq
      ];

      cacheEnv = {
        RUNNER_TOOL_CACHE = "${cacheRoot}/tools";
        XDG_CACHE_HOME = "${cacheRoot}/xdg";
        MISE_CACHE_DIR = "${cacheRoot}/mise";
        BUN_INSTALL_CACHE_DIR = "${cacheRoot}/bun";
        UV_CACHE_DIR = "${cacheRoot}/uv";
        CARGO_HOME = "${cacheRoot}/cargo";
        GOCACHE = "${cacheRoot}/go-build";
        GOMODCACHE = "${cacheRoot}/go-mod";
      };

      proxyEnv = lib.optionalAttrs cfg.trafficLog.enable {
        HTTP_PROXY = proxyUrl;
        HTTPS_PROXY = proxyUrl;
        http_proxy = proxyUrl;
        https_proxy = proxyUrl;
        NO_PROXY = "localhost,127.0.0.1,::1";
        no_proxy = "localhost,127.0.0.1,::1";
      };

      mkInstanceDaemon =
        name: inst:
        let
          stateDir = "${home}/${name}";
          workDir = "${cfg.dataDir}/work/${name}";
          runnerEnv =
            cacheEnv
            // proxyEnv
            // inst.extraEnvironment
            // {
              HOME = home;
              RUNNER_ROOT = stateDir;
              SHELL = "${pkgs.bash}/bin/bash";
              PATH = "${lib.makeBinPath (basePackages ++ cfg.extraPackages)}:/usr/bin:/bin:/usr/sbin:/sbin";
            };
          envExports = lib.concatLines (
            lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg (toString v)}") runnerEnv
          );
          runnerScript = pkgs.writeShellScript "github-runner-${name}" ''
            set -euo pipefail
            umask 077
            ${envExports}

            link_cache() {
              local path="$1" target="$2"
              mkdir -p "$target" "$(dirname "$path")"
              if [[ ! -e "$path" && ! -L "$path" ]]; then
                ln -s "$target" "$path"
              fi
            }

            link_cache "$HOME/Library/Developer/Xcode/DerivedData" ${lib.escapeShellArg "${cacheRoot}/xcode"}
            link_cache "$HOME/Library/Caches/org.swift.swiftpm" ${lib.escapeShellArg "${cacheRoot}/swiftpm"}

            if [[ ! -f "$RUNNER_ROOT/.runner" ]]; then
              IFS= read -r token
              if [[ "$token" == ghp_* || "$token" == github_pat_* ]]; then
                authFlag="--pat"
              else
                authFlag="--token"
              fi
              ${pkgs.github-runner}/bin/config.sh \
                --unattended \
                --disableupdate \
                --no-default-labels \
                --url ${lib.escapeShellArg "https://github.com/${inst.repo}"} \
                --name ${lib.escapeShellArg inst.name} \
                --labels ${lib.escapeShellArg (lib.concatStringsSep "," inst.labels)} \
                --work ${lib.escapeShellArg workDir} \
                "$authFlag" "$token"
            fi

            exec ${pkgs.github-runner}/bin/Runner.Listener run --startuptype service
          '';
        in
        lib.nameValuePair "github-runner-${name}" {
          script = ''
            set -euo pipefail
            [[ -d ${lib.escapeShellArg cfg.dataDir} ]] || exit 0
            /usr/bin/install -d -m 700 -o ${user} -g ${user} \
              ${lib.escapeShellArg home} \
              ${lib.escapeShellArg stateDir} \
              ${lib.escapeShellArg workDir} \
              ${lib.escapeShellArg cacheRoot}
            if [[ ! -f ${lib.escapeShellArg "${stateDir}/.runner"} ]]; then
              [[ -r ${lib.escapeShellArg tokenFile} ]] || {
                echo "github-runner-${name}: 缺少注册令牌文件 ${tokenFile}" >&2
                exit 1
              }
              exec /usr/bin/sudo -n -H -u ${user} -- ${runnerScript} < ${lib.escapeShellArg tokenFile}
            fi
            exec /usr/bin/sudo -n -H -u ${user} -- ${runnerScript} < /dev/null
          '';
          serviceConfig = {
            RunAtLoad = true;
            StartOnMount = true;
            KeepAlive.SuccessfulExit = false;
            ThrottleInterval = 60;
            Nice = 10;
            LowPriorityIO = true;
            StandardOutPath = "/Library/Logs/github-runner-${name}.log";
            StandardErrorPath = "/Library/Logs/github-runner-${name}.log";
          };
        };

      instanceModule =
        { name, ... }:
        {
          options = {
            repo = lib.mkOption {
              type = lib.types.str;
              description = "目标仓库（owner/repo）";
            };
            name = lib.mkOption {
              type = lib.types.str;
              default = "${config.networking.hostName}-${name}";
              description = "GitHub 上显示的 Runner 名称";
            };
            labels = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ "${config.networking.hostName}-macos" ];
              description = "Runner 标签列表";
            };
            extraEnvironment = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
              description = "附加环境变量";
            };
          };
        };
    in
    {
      options.shelken.githubRunner = {
        enable = mylib.mkBoolOpt false "是否启用声明式 macOS GitHub Actions Runner";
        dataDir = lib.mkOption {
          type = lib.types.str;
          default = "/Volumes/sakamoto-ci";
          description = "存放工作区与共享构建缓存的数据目录";
        };
        tokenSecret = lib.mkOption {
          type = lib.types.str;
          default = "github-runner/token";
          description = "sops 密钥键名（用于注册的 Fine-grained PAT）";
        };
        extraPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
          description = "注入 Runner PATH 的额外工具包";
        };
        cacheGc = {
          enable = mylib.mkBoolOpt true "是否每周回收共享构建缓存中长期未使用的目录";
          olderThanDays = lib.mkOption {
            type = lib.types.ints.positive;
            default = 14;
            description = "缓存子目录无文件更新超过该天数后清理";
          };
        };
        trafficLog = {
          enable = mylib.mkBoolOpt true "是否通过本机 gost 透明代理记录出站域名与下载字节数";
          port = lib.mkOption {
            type = lib.types.port;
            default = 18123;
            description = "本机 gost HTTP 代理监听端口";
          };
        };
        instances = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule instanceModule);
          default = { };
          description = "按仓库声明的 Runner 实例集合";
        };
      };

      config = lib.mkMerge [
        {
          home-manager.sharedModules = [ hmSops ];
          assertions = [
            {
              assertion = !cfg.enable || config.shelken.secrets.enable;
              message = "github-runner: 启用需要主机开启 secrets (shelken.secrets.enable = true)";
            }
            {
              assertion = !cfg.enable || cfg.instances != { };
              message = "github-runner: 启用时至少需要在 shelken.githubRunner.instances 中声明一个仓库";
            }
          ];
        }
        (lib.mkIf cfg.enable {
          users = {
            knownUsers = [ user ];
            knownGroups = [ user ];
            groups.${user}.gid = uid;
            users.${user} = {
              inherit uid home;
              gid = config.users.groups.${user}.gid;
              isHidden = true;
            };
          };

          launchd.daemons =
            (lib.mapAttrs' mkInstanceDaemon cfg.instances)
            // lib.optionalAttrs cfg.trafficLog.enable {
              github-runner-proxy = {
                script = ''
                  set -euo pipefail
                  /usr/bin/install -d -m 700 -o ${user} -g ${user} ${lib.escapeShellArg home}
                  exec /usr/bin/sudo -n -H -u ${user} -- ${pkgs.gost}/bin/gost -C ${gostConfig}
                '';
                serviceConfig = {
                  RunAtLoad = true;
                  KeepAlive = true;
                  StandardOutPath = "/Library/Logs/github-runner-proxy.log";
                  StandardErrorPath = "/Library/Logs/github-runner-proxy.log";
                };
              };
            };

          shelken.tasks.github-runner-cache-gc = lib.mkIf cfg.cacheGc.enable {
            when = "5:00";
            weekday = [ 0 ];
            script = ''
              cache=${lib.escapeShellArg cacheRoot}
              [[ -d "$cache" ]] || exit 0
              for dir in "$cache"/*; do
                [[ -d "$dir" && ! -L "$dir" ]] || continue
                if [[ -z "$(/usr/bin/find "$dir" -type f -mtime -${toString cfg.cacheGc.olderThanDays} -print -quit)" ]]; then
                  /bin/rm -rf "$dir"
                fi
              done
            '';
          };
        })
      ];
    };
}
