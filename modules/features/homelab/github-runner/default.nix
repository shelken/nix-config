{ inputs, ... }:
let
  hmRunner =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      cfg = osConfig.shelken.githubRunner;
      githubRunnerPkg = inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}.github-runner;
      homeDir = config.home.homeDirectory;
      stateRoot = "${homeDir}/.local/state/github-runner";
      logDir = "${homeDir}/Library/Logs/github-runner";
      trafficLogPath = "${logDir}/traffic.jsonl";
      cacheRoot = "${cfg.dataDir}/cache";
      proxyUrl = "http://127.0.0.1:${toString cfg.proxy.port}";
      tokenFile = config.sops.secrets.${cfg.tokenSecret}.path;
      appDir = "${homeDir}/Applications/GitHubRunner.app";
      appBin = "${appDir}/Contents/MacOS/GitHubRunner";
      launcherSrc = ./_launcher.swift;
      launcherHash = builtins.hashFile "sha256" launcherSrc;

      privateNetMatchers = [
        "10.0.0.0/8"
        "172.16.0.0/12"
        "192.168.0.0/16"
        "100.64.0.0/10"
        "127.0.0.0/8"
        "169.254.0.0/16"
        "::1/128"
        "fc00::/7"
        "fe80::/10"
        "localhost"
        "*.lan"
        "*.local"
        "*.localdomain"
        "*.ts.net"
      ];

      gostConfig = pkgs.writeText "github-runner-proxy.json" (
        builtins.toJSON (
          {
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
              (
                {
                  name = "runner-http";
                  addr = "127.0.0.1:${toString cfg.proxy.port}";
                  listener.type = "tcp";
                  handler.type = "http";
                }
                // lib.optionalAttrs cfg.proxy.blockPrivate {
                  bypass = "block-private";
                }
              )
            ];
          }
          // lib.optionalAttrs cfg.proxy.blockPrivate {
            bypasses = [
              {
                name = "block-private";
                matchers = privateNetMatchers;
              }
            ];
          }
        )
      );

      infoPlist = pkgs.writeText "GitHubRunner-Info.plist" ''
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleExecutable</key>
          <string>GitHubRunner</string>
          <key>CFBundleIdentifier</key>
          <string>space.ooooo.github-runner</string>
          <key>CFBundleName</key>
          <string>GitHubRunner</string>
          <key>CFBundlePackageType</key>
          <string>APPL</string>
          <key>CFBundleVersion</key>
          <string>1</string>
          <key>LSUIElement</key>
          <true/>
          <key>NSRemovableVolumesUsageDescription</key>
          <string>GitHub Actions Runner 需要在外置 CI 卷上创建工作区与构建缓存</string>
        </dict>
        </plist>
      '';

      trafficCli = pkgs.writers.writePython3Bin "github-runner-traffic" { } (
        builtins.replaceStrings [ "@trafficLogPath@" ] [ trafficLogPath ] (builtins.readFile ./_traffic.py)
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
        DOTNET_BUNDLE_EXTRACT_BASE_DIR = "${cacheRoot}/dotnet";
        HOMEBREW_CACHE = "${cacheRoot}/homebrew";
        npm_config_cache = "${cacheRoot}/npm";
      };

      proxyEnv = {
        HTTP_PROXY = proxyUrl;
        HTTPS_PROXY = proxyUrl;
        http_proxy = proxyUrl;
        https_proxy = proxyUrl;
        NO_PROXY = "localhost,127.0.0.1,::1";
        no_proxy = "localhost,127.0.0.1,::1";
      };

      jobStartedHook = pkgs.writeShellScript "github-runner-job-started.sh" ''
        set -euo pipefail
        allowed_owners=( ${lib.escapeShellArgs cfg.allowedOwners} )
        allowed_actors=( ${lib.escapeShellArgs cfg.allowedActors} )

        in_list() {
          local needle="$1"
          shift
          local item
          for item in "$@"; do
            [[ "$needle" == "$item" ]] && return 0
          done
          return 1
        }

        owner="''${GITHUB_REPOSITORY_OWNER:-}"
        actor="''${GITHUB_ACTOR:-}"
        trigger="''${GITHUB_TRIGGERING_ACTOR:-}"
        event="''${GITHUB_EVENT_NAME:-}"

        if ! in_list "$owner" "''${allowed_owners[@]}"; then
          echo "github-runner: 拒绝非允许仓库属主 (''${owner})" >&2
          exit 1
        fi

        if ! in_list "$actor" "''${allowed_actors[@]}"; then
          echo "github-runner: 拒绝非允许触发者 GITHUB_ACTOR=''${actor}" >&2
          exit 1
        fi

        if [[ -n "$trigger" ]] && ! in_list "$trigger" "''${allowed_actors[@]}"; then
          echo "github-runner: 拒绝非允许触发者 GITHUB_TRIGGERING_ACTOR=''${trigger}" >&2
          exit 1
        fi

        case "$event" in
          pull_request|pull_request_target|pull_request_review|pull_request_review_comment)
            if [[ -z "''${GITHUB_EVENT_PATH:-}" || ! -r "''${GITHUB_EVENT_PATH}" ]]; then
              echo "github-runner: 缺少 PR 事件载荷，拒绝执行 (''${event})" >&2
              exit 1
            fi
            pr_author=$(${pkgs.jq}/bin/jq -r '.pull_request.user.login // ""' "$GITHUB_EVENT_PATH")
            pr_head_owner=$(${pkgs.jq}/bin/jq -r '.pull_request.head.repo.owner.login // ""' "$GITHUB_EVENT_PATH")
            if ! in_list "$pr_author" "''${allowed_actors[@]}"; then
              echo "github-runner: 拒绝非允许 PR 作者 (''${pr_author})" >&2
              exit 1
            fi
            if ! in_list "$pr_head_owner" "''${allowed_owners[@]}"; then
              echo "github-runner: 拒绝外部 fork PR (head owner=''${pr_head_owner})" >&2
              exit 1
            fi
            ;;
        esac

        if [[ -d "''${GITHUB_WORKSPACE:-}/.git" ]]; then
          /usr/bin/find "''${GITHUB_WORKSPACE}/.git" -maxdepth 3 -name "*.lock" -delete 2>/dev/null || true
          ${pkgs.git}/bin/git -C "''${GITHUB_WORKSPACE}" worktree prune 2>/dev/null || true
        fi

        ${lib.optionalString cfg.cacheGc.enable ''
          gc_stamp=${lib.escapeShellArg "${stateRoot}/last-cache-gc"}
          now=$(date +%s)
          last=$(cat "$gc_stamp" 2>/dev/null || echo 0)
          if (( now - last >= 604800 )) && [[ -d ${lib.escapeShellArg cacheRoot} ]]; then
            for dir in ${lib.escapeShellArg cacheRoot}/*; do
              [[ -d "$dir" && ! -L "$dir" ]] || continue
              if [[ -z "$(/usr/bin/find "$dir" -type f -mtime -${toString cfg.cacheGc.olderThanDays} -print -quit)" ]]; then
                /usr/bin/find "$dir" -mindepth 1 -delete
              fi
            done
            if [[ -d ${lib.escapeShellArg "${cfg.dataDir}/tmp"} ]]; then
              /usr/bin/find ${lib.escapeShellArg "${cfg.dataDir}/tmp"} -mindepth 2 -mtime +${toString cfg.cacheGc.olderThanDays} -delete
            fi
            mkdir -p ${lib.escapeShellArg stateRoot}
            printf '%s\n' "$now" > "$gc_stamp"
          fi
        ''}
      '';

      mkInstanceScript =
        name: inst:
        let
          stateDir = "${stateRoot}/${name}";
          workDir = "${cfg.dataDir}/work/${name}";
          tmpDir = "${cfg.dataDir}/tmp/${name}";
          xcodeDerivedData = "${cacheRoot}/xcode/DerivedData";
          runnerEnv =
            cacheEnv
            // proxyEnv
            // inst.extraEnvironment
            // {
              ACTIONS_RUNNER_HOOK_JOB_STARTED = "${jobStartedHook}";
              RUNNER_ROOT = stateDir;
              TMPDIR = tmpDir;
              SHELL = "${pkgs.bash}/bin/bash";
              PATH = "${lib.makeBinPath (basePackages ++ cfg.extraPackages)}:/usr/bin:/bin:/usr/sbin:/sbin";
            };
          envExports = lib.concatLines (
            lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg (toString v)}") runnerEnv
          );
        in
        pkgs.writeShellScript "github-runner-${name}" ''
          set -euo pipefail
          umask 077
          ${envExports}

          [[ -d ${lib.escapeShellArg cfg.dataDir} ]] || exit 0
          mkdir -p ${lib.escapeShellArg stateDir} ${lib.escapeShellArg workDir} ${lib.escapeShellArg tmpDir} ${lib.escapeShellArg cacheRoot} ${lib.escapeShellArg xcodeDerivedData}
          cd ${lib.escapeShellArg stateDir}

          if [[ ! -f "$RUNNER_ROOT/.runner" ]]; then
            [[ -r ${lib.escapeShellArg tokenFile} ]] || {
              echo "github-runner-${name}: 缺少注册令牌文件 ${tokenFile}" >&2
              exit 1
            }
            token=$(cat ${lib.escapeShellArg tokenFile})
            if [[ "$token" == ghp_* || "$token" == github_pat_* ]]; then
              authFlag="--pat"
            else
              authFlag="--token"
            fi
            ${githubRunnerPkg}/bin/config.sh \
              --unattended \
              --disableupdate \
              --no-default-labels \
              --url ${lib.escapeShellArg "https://github.com/${inst.repo}"} \
              --name ${lib.escapeShellArg inst.name} \
              --labels ${lib.escapeShellArg (lib.concatStringsSep "," inst.labels)} \
              --work ${lib.escapeShellArg workDir} \
              "$authFlag" "$token"
          fi

          exec ${githubRunnerPkg}/bin/Runner.Listener run --startuptype service
        '';

      mkInstanceAgent =
        name: _inst:
        lib.nameValuePair "github-runner-${name}" {
          enable = true;
          config = {
            Label = "space.ooooo.github-runner-${name}";
            ProgramArguments = [
              appBin
              name
            ];
            RunAtLoad = true;
            StartOnMount = true;
            KeepAlive.SuccessfulExit = false;
            ThrottleInterval = 60;
            Nice = 10;
            StandardOutPath = "${logDir}/runner-${name}.log";
            StandardErrorPath = "${logDir}/runner-${name}.log";
          };
        };

      proxyStart = pkgs.writeShellScript "github-runner-proxy-start" ''
        set -euo pipefail
        mkdir -p ${lib.escapeShellArg logDir}
        exec ${pkgs.gost}/bin/gost -C ${gostConfig}
      '';
    in
    {
      sops.secrets = lib.mkIf osConfig.shelken.secrets.enable {
        ${cfg.tokenSecret} = { };
      };

      home.packages = [ trafficCli ];

      home.file = lib.mapAttrs' (
        name: inst:
        lib.nameValuePair ".config/github-runner/instances/${name}" {
          source = mkInstanceScript name inst;
          onChange = ''
            /bin/launchctl kickstart -k "gui/$(/usr/bin/id -u)/space.ooooo.github-runner-${name}" >/dev/null 2>&1 || true
          '';
        }
      ) cfg.instances;

      home.activation.buildGitHubRunnerApp = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        app_dir=${lib.escapeShellArg appDir}
        app_bin=${lib.escapeShellArg appBin}
        stamp="$app_dir/Contents/.launcher-sha256"
        mkdir -p "$app_dir/Contents/MacOS" ${lib.escapeShellArg logDir} ${lib.escapeShellArg stateRoot}
        if [[ ! -x "$app_bin" || "$(cat "$stamp" 2>/dev/null || true)" != ${lib.escapeShellArg launcherHash} ]]; then
          /bin/cp -f ${lib.escapeShellArg "${infoPlist}"} "$app_dir/Contents/Info.plist"
          /bin/chmod 644 "$app_dir/Contents/Info.plist"
          /usr/bin/swiftc -O ${lib.escapeShellArg "${launcherSrc}"} -o "$app_bin"
          /usr/bin/codesign --force --sign - --identifier space.ooooo.github-runner "$app_dir"
          printf '%s\n' ${lib.escapeShellArg launcherHash} > "$stamp"
        fi
      '';

      launchd.agents = (lib.mapAttrs' mkInstanceAgent cfg.instances) // {
        github-runner-proxy = {
          enable = true;
          config = {
            Label = "space.ooooo.github-runner-proxy";
            ProgramArguments = [ "${proxyStart}" ];
            RunAtLoad = true;
            KeepAlive = true;
            StandardOutPath = "${logDir}/proxy.log";
            StandardErrorPath = "${logDir}/proxy.log";
          };
        };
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
      ...
    }:
    let
      cfg = config.shelken.githubRunner;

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
        allowedOwners = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ myvars.username ];
          description = "允许执行作业的仓库属主与 PR head 仓库属主白名单";
        };
        allowedActors = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            myvars.username
            "github-actions[bot]"
          ];
          description = "允许触发作业与发起 PR 的 GitHub 账号白名单";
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
        proxy = {
          port = lib.mkOption {
            type = lib.types.port;
            default = 18123;
            description = "本机 gost HTTP 代理监听端口";
          };
          blockPrivate = mylib.mkBoolOpt true "是否由本机代理拦截私网、Tailscale 与本机回环目标";
        };
        instances = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule instanceModule);
          default = { };
          description = "按仓库声明的 Runner 实例集合";
        };
      };

      config = {
        home-manager.sharedModules = [ hmRunner ];
        system.defaults.CustomUserPreferences."com.apple.dt.Xcode" = {
          IDECustomDerivedDataLocation = "${cfg.dataDir}/cache/xcode/DerivedData";
        };
        assertions = [
          {
            assertion = config.shelken.secrets.enable;
            message = "github-runner: 需要主机开启 secrets (shelken.secrets.enable = true)";
          }
          {
            assertion = cfg.instances != { };
            message = "github-runner: 至少需要在 shelken.githubRunner.instances 中声明一个仓库";
          }
        ];
      };
    };
}
