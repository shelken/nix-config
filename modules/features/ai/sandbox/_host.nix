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

  snapshotCmd = lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
    # APFS 本地快照，普通用户即可执行；系统会在磁盘紧张时清除，只用于撤销近期误删
    "/usr/bin/tmutil"
    "localsnapshot"
  ];

  guestPaths = {
    config_mount = manifest.guestPaths.configMount;
    contexts_dir = manifest.guestPaths.contextsDir;
    data_dir = manifest.guestPaths.dataDir;
  };

  miseCfg = {
    host_dir = manifest.miseLayer.hostDir;
    guest_mount = manifest.miseLayer.guestMount;
    url_replacements_file = manifest.miseUrlReplacementsFile;
  };

  delegateCfg = {
    default_node = delegate.defaultNode;
    nodes = delegate.nodes;
    root_dir = delegate.rootDir;
  };

  unifiedExtras = {
    mount_nix_store = true;
    msb_home = msbHome;
    msb_config = "${msbConfig}";
    publish_dir = manifest.statePaths.publishDir;
    host_credentials = credentials.host_credentials;
    host_secret_files = credentials.host_secret_files;
    snapshot_cmd = snapshotCmd;
    mise = {
      host_dir = manifest.miseLayer.hostDir;
      url_replacements_file = manifest.miseUrlReplacementsFile;
    };
    npm_rc_file = manifest.npmConfigFile;
    delegate = delegateCfg;
  };

  unifiedConfig =
    pkgs.runCommandLocal "sb-config.yaml"
      {
        nativeBuildInputs = [ pkgs.yq-go ];
        unifiedJSON = builtins.toJSON unifiedExtras;
      }
      ''
        yq '. * env(unifiedJSON)' ${policyFile} > "$out"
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
    snapshot_cmd = snapshotCmd;
    guest = guestPaths;
    mise = miseCfg;
    npm_rc_file = manifest.npmConfigFile;
    delegate = delegateCfg;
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
  inherit unifiedConfig;
  packages = [ sb ] ++ harnessSbs;
  sessionVariables = {
    MSB_HOME = msbHome;
    MSB_CONFIG_PATH = "${msbConfig}";
  };
}
