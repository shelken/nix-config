{
  flake.modules.homeManager.ai =
    {
      config,
      lib,
      mylib,
      pkgs,
      ...
    }:
    let
      inherit (config.shelken.dev.ai) instructions;
      linkOmp = rel: mylib.mkConfigFile config (./. + "/${rel}");

      ompManifest = builtins.fromJSON (builtins.readFile ./plugins/package.json);
      sandboxExclude = ompManifest.sandboxExclude or [ ];
      unknownExcludes = builtins.filter (n: !(ompManifest.dependencies ? ${n})) sandboxExclude;
      sandboxManifest =
        assert lib.assertMsg (
          unknownExcludes == [ ]
        ) "omp plugins/package.json 的 sandboxExclude 有 dependencies 里不存在的条目: ${toString unknownExcludes}";
        (pkgs.formats.json { }).generate "omp-sandbox-plugin-manifest.json" (
          builtins.removeAttrs ompManifest [ "sandboxExclude" ]
          // {
            dependencies = builtins.removeAttrs ompManifest.dependencies sandboxExclude;
          }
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
          name = ".omp/agent/extensions/${name}";
          value = linkOmp "extensions/${name}";
        }) extensionEntries
      );
    in
    {
      config = {
        shelken.secrets.opEnv.MNEMOPI_EMBEDDING_API_KEY = "Agent/MNEMOPI_EMBEDDING_API_KEY";
        shelken.secrets.wrappers = [ "omp" ];
        shelken.secrets.wrapperEnv.omp.AGENT_HARNESS = "omp";

        shelken.dev.sandbox.writableRoots = [ ".omp/agent" ];

        shelken.dev.tools.omp = {
          sandboxCommand = "omp";
          mise = {
            name = "npm:@oh-my-pi/pi-coding-agent";
            version = "latest";
            trust_policy_excludes = [ "chromium-bidi@157.0.8090-0" ];
          };
          env = {
            MNEMOPI_EMBEDDING_DIM = "3072";
            AGY_ACP_LEAN_AGENT_OPT_IN = "false";
          };
          # EXTERNAL: OMP 只在 $XDG_DATA_HOME/omp 已存在时才把插件放进 XDG 目录
          sandboxDirs = [
            "$XDG_DATA_HOME/omp"
            "$XDG_STATE_HOME/omp"
            "$XDG_CACHE_HOME/omp"
          ];
          sandboxEnv = {
            SB_OMP_MANIFEST = "$SB_CONFIG_DIR/.omp/agent/plugins-package.json";
            SB_BUN_CACHE_DIR = "$SB_MISE_CACHE_DIR/bun-cache";
          };
          postInstall = ''
            bash ${./plugins/install.sh} "''${SB_OMP_MANIFEST:-${./plugins/package.json}}"
          '';
          sandboxFiles = {
            ".omp/agent/plugins-package.json" = sandboxManifest;
          }
          // lib.optionalAttrs (instructions.sandbox != null) {
            ".omp/agent/AGENTS.md" = instructions.sandbox;
          };
          files = {
            ".omp/agent/AGENTS.md" = instructions.host;
            ".omp/agent/config.yml" = linkOmp "config.yml";
            ".omp/agent/keybindings.yml" = linkOmp "keybindings.yml";
            ".omp/agent/permissions.yaml" = linkOmp "permissions.yaml";
            ".omp/agent/models.yml" = linkOmp "models.yml";
          }
          // extensionLinks;
        };

        shelken.backup.app.omp = [
          "${config.home.homeDirectory}/.omp/agent/sessions"
        ];
        shelken.sessionArchive.app.omp = [
          "${config.home.homeDirectory}/.omp/agent/sessions"
        ];
      };
    };
}
