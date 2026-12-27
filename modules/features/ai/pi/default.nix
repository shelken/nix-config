{
  flake.modules.homeManager.ai =
    {
      pkgs,
      config,
      lib,
      mylib,
      ...
    }:
    let
      jsonFormat = pkgs.formats.json { };
      linkPi = rel: mylib.mkConfigFile config (./. + "/${rel}");
      linkPiConfig = rel: mylib.mkConfigFile config (./configs + "/${rel}");

      generatedModels =
        pkgs.runCommand "pi-models.json"
          {
            nativeBuildInputs = [
              pkgs.yj
              pkgs.jq
            ];
          }
          ''
            yj < ${../omp/models.yml} > omp-models.json
            yj < ${./models.yml} > pi-models.json
            jq -S -s -f ${./models.jq} omp-models.json pi-models.json > $out
          '';

      piSettings = builtins.fromJSON (builtins.readFile ./settings.json);
      sandboxExclude = map unversioned (piSettings.sandboxExclude or [ ]);
      excludeSet = lib.genAttrs sandboxExclude (_: true);
      unversioned =
        s:
        let
          m = builtins.match "(npm:@?[^@]+)(@.*)?" s;
        in
        if m == null then s else builtins.head m;
      entrySource = p: unversioned (if builtins.isString p then p else p.source);
      packageSources = map entrySource piSettings.packages;
      packageSet = lib.genAttrs packageSources (_: true);
      unknownExcludes = builtins.filter (n: !(packageSet ? ${n})) sandboxExclude;
      sandboxSettings =
        assert lib.assertMsg (
          unknownExcludes == [ ]
        ) "pi settings.json 的 sandboxExclude 有 packages 里不存在的条目: ${toString unknownExcludes}";
        pkgs.writeText "pi-settings-sandbox.json" (
          builtins.toJSON (
            builtins.removeAttrs piSettings [ "sandboxExclude" ]
            // {
              packages = builtins.filter (p: !(excludeSet ? ${entrySource p})) piSettings.packages;
            }
          )
        );

      npmDeclared = map (s: lib.removePrefix "npm:" s) (
        builtins.filter (lib.hasPrefix "npm:") packageSources
      );

      extensionEntries =
        let
          entries = builtins.readDir ./extensions;
        in
        builtins.filter (
          name:
          let
            type = entries.${name};
          in
          type == "directory"
          || (type == "regular" && lib.hasSuffix ".ts" name && !lib.hasSuffix ".test.ts" name)
        ) (builtins.attrNames entries);
      extensionLinks = lib.listToAttrs (
        map (name: {
          name = ".pi/agent/extensions/${name}";
          value = linkPi "extensions/${name}";
        }) extensionEntries
      );

      explicitFiles = {
        ".config/rpiv-web-tools/config.json".source = jsonFormat.generate "rpiv-web-tools-config.json" {
          interceptors = {
            github = true;
          };
          provider = "exa";
        };

        ".pi/agent/settings.json" = linkPi "settings.json";
        ".pi/agent/keybindings.json" = linkPi "keybindings.json";
        ".pi/agent/models.json" = {
          source = generatedModels;
          force = true;
        };
        ".pi/agent/permissions.yaml" = mylib.mkConfigFile config ../omp/permissions.yaml;

        # EXTERNAL: pi-fff 插件固定从 piDataDir() 读持久化配置，PI_CODING_AGENT_DIR 未设置时落在 ~/.pi/agent/pi-fff.json
        ".pi/agent/pi-fff.json" = {
          source = jsonFormat.generate "pi-fff.json" {
            mode = "override";
          };
          force = true;
        };
        # EXTERNAL: pi-intercom 路径由 getAgentDirPath() 决定，无独立环境变量，沿用 ~/.pi/agent/intercom/config.json
        ".pi/agent/intercom/config.json".source = jsonFormat.generate "pi-intercom-config.json" {
          inboundTrigger = "always";
        };

        ".pi/agent/extensions/pi-rename.json" = linkPiConfig "pi-rename.json";
        ".pi/agent/extensions/pi-dynamic-models/config.json" = linkPiConfig "pi-dynamic-models.json";
        ".pi/agent/extensions/subdir-context.ts" =
          mylib.mkConfigFile config ../omp/extensions/subdir-context.ts;
        ".pi/agent/extensions/guard" = mylib.mkConfigFile config ../omp/extensions/guard;
      };
      extCollisions = builtins.filter (k: explicitFiles ? ${k}) (builtins.attrNames extensionLinks);
    in
    {
      imports = [ ./_theme.nix ];

      shelken.secrets.wrappers = [ "pi" ];
      shelken.secrets.wrapperEnv.pi.AGENT_HARNESS = "pi";

      shelken.dev.sandbox.writableRoots = [ ".pi/agent" ];
      shelken.dev.ai.instructionTargets = [ ".pi/agent/AGENTS.md" ];

      # pi 只在 `pi install` / `pi remove` 时改 npm/package.json，启动时只补装缺失的包、从不清理；
      # settings.json 由本仓库声明，删掉一行 pi 并不知情，旧包会一直留在安装目录。
      home.activation.piPruneNpm = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        npm_dir="${config.home.homeDirectory}/.pi/agent/npm"
        if [ -f "$npm_dir/package.json" ]; then
          stale=$(${pkgs.jq}/bin/jq -r --argjson keep '${builtins.toJSON npmDeclared}' \
            '(.dependencies // {}) | keys - $keep | .[]' "$npm_dir/package.json")
          if [ -n "$stale" ]; then
            run ${pkgs.bun}/bin/bun remove --cwd "$npm_dir" $stale \
              || warnEcho "pi npm 残留清理失败，下次激活重试"
          fi
        fi
      '';

      shelken.dev.tools.pi = {
        sandboxCommand = "pi";
        mise = {
          name = "npm:@earendil-works/pi-coding-agent";
          version = "latest";
        };
        env = {
          FFF_ENABLE_HOME_SCAN = "0";
        };
        sandboxFiles = {
          ".pi/agent/settings.json" = sandboxSettings;
        };
        files =
          assert lib.assertMsg (
            extCollisions == [ ]
          ) "pi/default.nix: 自动发现扩展与显式 files 重名：${toString extCollisions}";
          explicitFiles // extensionLinks;
      };

      shelken.backup.app.pi = [
        "${config.home.homeDirectory}/.pi/agent/sessions"
      ];
      shelken.sessionArchive.app.pi = [
        "${config.home.homeDirectory}/.pi/agent/sessions"
      ];
    };
}
