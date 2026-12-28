{
  pkgs,
  lib,
  nixpkgs,
  manifest,
  hostName,
}:
let
  linuxSystem = "${pkgs.stdenv.hostPlatform.parsed.cpu.name}-linux";
  linuxPkgs = nixpkgs.legacyPackages.${linuxSystem};
  toolsCfg = manifest.tools;
  hostCommandsCfg = manifest.hostCommands;
  inherit (manifest) miseLayer guestPaths;

  gitConfig = (pkgs.formats.gitIni { }).generate "sandbox-git-config" (
    {
      user = manifest.gitUser;
      credential."https://github.com".helper = "!gh auth git-credential";
      url."https://github.com/".insteadOf = "git@github.com:";
    }
    // lib.optionalAttrs (toolsCfg ? agent-co-authored-by-hook) {
      hook."agent-co-authored-by" = {
        event = "prepare-commit-msg";
        command = "${toolsCfg.agent-co-authored-by-hook.package linuxPkgs}/bin/agent-co-authored-by-hook";
      };
    }
  );

  baseTools = [ linuxPkgs.dig ];

  sharedTools = builtins.map (
    tool: if lib.isFunction tool.package then tool.package linuxPkgs else linuxPkgs.${tool.package}
  ) (builtins.filter (tool: tool.package != null) (builtins.attrValues toolsCfg));

  hostCommandStubs = pkgs.runCommand "sandbox-host-command-stubs" { } (
    ''
      mkdir -p "$out/bin"
    ''
    + lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: reason: ''
        cat <<'EOF' > "$out/bin/${name}"
        #!/bin/sh
        echo "[-] 错误: ${name} 是宿主控制命令，沙箱内无法执行: ${reason}"
        exit 1
        EOF
        chmod +x "$out/bin/${name}"
      '') hostCommandsCfg
    )
  );

  guestEnv = linuxPkgs.buildEnv {
    name = "sandbox-guest-env";
    paths = baseTools ++ sharedTools ++ [ hostCommandStubs ];
  };

  guestBinPath = "${guestEnv}/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";

  postInstallHook = linuxPkgs.writeShellScript "sandbox-guest-postinstall-hook" (
    ''
      set -euo pipefail
    ''
    + lib.concatStringsSep "\n" (
      lib.concatMap (
        name:
        let
          tool = toolsCfg.${name};
        in
        lib.optional (tool.postInstall != null) ''
          echo "[sb sync] 执行 ${name} postInstall..."
          ${tool.postInstall}
        ''
      ) (builtins.attrNames toolsCfg)
    )
  );

  exportsOf =
    vars: lib.concatMapStrings (name: "export ${name}=\"${vars.${name}}\"\n") (builtins.attrNames vars);
  toolEnvExports = lib.concatMapStrings (tool: exportsOf tool.env + exportsOf tool.sandboxEnv) (
    builtins.attrValues toolsCfg
  );
  guestDirs = lib.concatMapStringsSep " " (d: "\"${d}\"") (
    [
      "$SB_DATA_DIR/mise"
      "$XDG_DATA_HOME/mise"
      "$XDG_CACHE_HOME/mise"
      "$XDG_CONFIG_HOME/mise"
      "$MISE_SHIMS_DIR"
    ]
    ++ lib.concatMap (tool: tool.sandboxDirs) (builtins.attrValues toolsCfg)
  );

  guestEnvSh = pkgs.writeText "guest-env.sh" ''
    export HOME="''${HOME:-/root}"
    export AGENT_SANDBOX=${lib.escapeShellArg hostName}
    export SB_CONFIG_MOUNT=${guestPaths.configMount}
    export SB_CONFIG_DIR=${guestPaths.configDir}
    export SB_CONTEXTS_DIR=${guestPaths.contextsDir}
    export SB_DATA_DIR=${guestPaths.dataDir}
    export SB_MISE_LAYER=${miseLayer.guestMount}
    export XDG_DATA_HOME="$SB_DATA_DIR/xdg/data"
    export XDG_STATE_HOME="$SB_DATA_DIR/xdg/state"
    export XDG_CACHE_HOME="$SB_DATA_DIR/xdg/cache"
    export XDG_CONFIG_HOME="$SB_DATA_DIR/xdg/config"
    export SB_MISE_DATA_DIR="$SB_MISE_LAYER/${miseLayer.dataSub}"
    export SB_MISE_CACHE_DIR="$SB_MISE_LAYER/${miseLayer.cacheSub}"
    export MISE_DATA_DIR="$SB_MISE_DATA_DIR"
    export MISE_CACHE_DIR="$XDG_CACHE_HOME/mise"
    export MISE_STATE_DIR="$XDG_STATE_HOME/mise"
    export MISE_SHIMS_DIR="$XDG_DATA_HOME/mise/shims"
    export MISE_SYSTEM_CONFIG_FILE="$SB_CONFIG_DIR/mise.toml"
    export MISE_GLOBAL_CONFIG_FILE="$SB_DATA_DIR/mise/config.toml"
    export GIT_CONFIG_GLOBAL=${gitConfig}
    if [ -n "''${GITHUB_TOKEN:-}" ]; then
      export NIX_CONFIG="''${NIX_CONFIG:+$NIX_CONFIG
    }extra-access-tokens = github.com=$GITHUB_TOKEN"
    fi
    export GIT_SSL_CAINFO=/etc/ssl/certs/ca-certificates.crt
    ${toolEnvExports}export PATH="$MISE_SHIMS_DIR:$SB_CONFIG_DIR/bin:${guestBinPath}"
    mkdir -p ${guestDirs}
  '';
in
{
  inherit guestEnvSh postInstallHook;
}
