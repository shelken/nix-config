{
  pkgs,
  lib,
  agentSandbox,
  manifest,
  guest,
  policyFile,
  delegate,
  hostSecretFiles,
}:
let
  msbHome = manifest.statePaths.msbHome;
  cacheDir = manifest.statePaths.cacheDir;

  msbConfig = (pkgs.formats.json { }).generate "microsandbox-config.json" {
    version = 1;
    home = msbHome;
    paths.cache = cacheDir;
    sandbox_defaults.disable_metrics_sample = true;
  };

  credentials = {
    host_credentials = true;
    host_secret_files = hostSecretFiles;
  };

  standalonePolicy =
    pkgs.runCommandLocal "sb-config.yaml"
      {
        nativeBuildInputs = [ pkgs.yq-go ];
        credentialsJSON = builtins.toJSON credentials;
      }
      ''
        yq 'pick(["cpus", "memory", "idle_timeout", "volume", "mount_roots", "network", "secrets"])
          | del(.volume.name) | . * env(credentialsJSON)' ${policyFile} > "$out"
      '';

  sbConfig = (pkgs.formats.json { }).generate "sb-config.json" {
    inherit (credentials) host_credentials host_secret_files;
    msb_config = "${msbConfig}";
    msb_home = msbHome;
    policy_yaml = "${policyFile}";
    publish_dir = manifest.statePaths.publishDir;
    launcher = "${guest.launcher}";
    guest_status = "${guest.guestStatus}";
    guest_sync = "${guest.syncGuestScript}";
    sync_lock = "${manifest.miseLayer.hostDir}/.sync.lock";
    # APFS 本地快照，普通用户即可执行；系统会在磁盘紧张时清除，只用于撤销近期误删
    snapshot_cmd = lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
      "/usr/bin/tmutil"
      "localsnapshot"
    ];
    guest = {
      config_mount = manifest.guestPaths.configMount;
      contexts_dir = manifest.guestPaths.contextsDir;
      data_dir = manifest.guestPaths.dataDir;
    };
    mise = {
      host_dir = manifest.miseLayer.hostDir;
      guest_mount = manifest.miseLayer.guestMount;
      url_replacements_file = manifest.miseUrlReplacementsFile;
    };
    npm_rc_file = manifest.npmConfigFile;
    delegate = {
      default_node = delegate.defaultNode;
      nodes = delegate.nodes;
      root_dir = delegate.rootDir;
    };
  };

  sb = agentSandbox.lib.mkSb {
    inherit pkgs sbConfig;
  };

  harnessSbs = lib.concatMap (
    tool:
    lib.optional (tool.sandboxCommand != null) (
      pkgs.writeShellScriptBin "${tool.sandboxCommand}-sb" ''
        set -euo pipefail
        ${lib.optionalString (tool.sandboxCommand == "pi") "export HERDR_AGENT=pi"}
        exec ${sb}/bin/sb run ${tool.sandboxCommand} "$@"
      ''
    )
  ) (builtins.attrValues manifest.tools);
in
{
  inherit standalonePolicy;
  packages = [ sb ] ++ harnessSbs;
  sessionVariables = {
    MSB_HOME = msbHome;
    MSB_CONFIG_PATH = "${msbConfig}";
  };
}
