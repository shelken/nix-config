{ ... }:
{
  flake.modules.darwin.github-runner =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      user = "_github-runner";
      uid = 533;
      home = "/private/var/lib/github-runner";
      volume = "/Volumes/sakamoto-ci";
      data = config.shelken.limaHost.externalDisk;
      pfRules = pkgs.writeText "sakamoto-ci.pf" ''
        block return out quick proto { tcp udp } from any to { 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 ::1 ::ffff:0.0.0.0/104 ::ffff:10.0.0.0/104 ::ffff:100.64.0.0/106 ::ffff:127.0.0.0/104 ::ffff:169.254.0.0/112 ::ffff:172.16.0.0/108 ::ffff:192.168.0.0/112 fc00::/7 fe80::/10 } user ${toString uid}
      '';
      version = "2.339.1";
      archive = pkgs.fetchurl {
        url = "https://github.com/actions/runner/releases/download/v${version}/actions-runner-osx-arm64-${version}.tar.gz";
        sha256 = "7858ee3f0b31047857e4d2a5ab1858ac57dc585152033cc3c806434376826962";
      };
      repo = "shelken/tinycast";
      volumeInfo = ''
        volume=${lib.escapeShellArg volume}
        root="$volume/runner"
        identity=/private/var/db/github-runner-volume
        ${builtins.readFile ./volume.sh}
      '';
      volumeCheck = ''
        ${volumeInfo}
        [[ -s "$identity" && "$uuid" == "$(<"$identity")" ]]
        [[ "$(field "$info" GlobalPermissionsEnabled)" == true ]]
        [[ -d "$root" && ! -L "$root" && -w "$root" ]]
      '';
      toolCaches = {
        RUNNER_TOOL_CACHE = "tools";
        XDG_CACHE_HOME = "xdg";
        MISE_CACHE_DIR = "mise";
        BUN_INSTALL_CACHE_DIR = "bun";
        UV_CACHE_DIR = "uv";
        CARGO_HOME = "cargo";
        GOCACHE = "go-build";
        GOMODCACHE = "go-mod";
      };
      nativeCaches = {
        xcode = "Library/Developer/Xcode/DerivedData";
        swiftpm = "Library/Caches/org.swift.swiftpm";
      };
      cacheNames = builtins.attrValues toolCaches ++ builtins.attrNames nativeCaches;
      metrics = pkgs.writeShellScript "runner-metrics" ''
        exec ${pkgs.python3}/bin/python3 -I ${./metrics.py} "$@"
      '';
      jobCompleted = pkgs.writeShellScript "runner-job-completed.sh" ''
        ${metrics} finish || echo "Runner 观测未完成" >&2
      '';
      jobStarted = pkgs.writeShellScript "runner-job-started.sh" ''
        set -euo pipefail
        workflow=${repo}/.github/workflows/sync-upstream-release.yml@refs/heads/main
        ${builtins.readFile ./job-started.sh}
        ${volumeCheck}
        ${builtins.readFile ./storage.sh}
        ${lib.concatLines (
          lib.mapAttrsToList (name: path: ''link_cache "$HOME/${path}" ${name}'') nativeCaches
        )}
        ${metrics} start "$PPID" "$root/metrics" ${lib.escapeShellArgs cacheNames} <<< "$cacheUsage" ||
          echo "Runner 观测未启动" >&2
      '';
      runner = pkgs.writeShellScriptBin "sakamoto-runner" ''
        set -euo pipefail
        export HOME=${home}
        export SHELL=${pkgs.bash}/bin/bash
        export PATH=${
          lib.makeBinPath [
            pkgs.bash
            pkgs.gh
            pkgs.jq
            pkgs.swiftlint
          ]
        }:/usr/bin:/bin:/usr/sbin:/sbin
        export ACTIONS_RUNNER_HOOK_JOB_STARTED=${jobStarted}
        export ACTIONS_RUNNER_HOOK_JOB_COMPLETED=${jobCompleted}
        archive=${archive}
        repository=https://github.com/${repo}
        ${volumeCheck}
        ${lib.concatLines (
          lib.mapAttrsToList (env: name: ''export ${env}="$root/cache/${name}"'') toolCaches
        )}
        ${builtins.readFile ./runner.sh}
      '';
    in
    {
      assertions = [
        {
          assertion = data != null;
          message = "github-runner: 需要主机配置 shelken.limaHost.externalDisk";
        }
      ];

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

      environment.systemPackages = [ runner ];

      launchd.daemons.github-runner = {
        script = ''
          set -euo pipefail
          exec > >(/usr/bin/logger -t sakamoto-runner) 2>&1
          user=${user}
          data=${lib.escapeShellArg (if data != null then data else "")}
          /usr/bin/install -d -m 700 -o "$user" -g "$user" ${home}
          [[ -d ${lib.escapeShellArg volume} ]] || exit 0
          ${volumeInfo}
          ${builtins.readFile ./prepare-volume.sh}
          [[ -f ${home}/.runner ]] || exit 0
          rules=${pfRules}
          ${builtins.readFile ./network.sh}
          /usr/bin/sudo -n -H -u "$user" -- ${runner}/bin/sakamoto-runner listen &
          child=$!
          trap 'kill -TERM "$child" 2>/dev/null || true; wait "$child" || true; exit 0' TERM INT HUP
          wait "$child"
        '';
        serviceConfig = {
          RunAtLoad = true;
          StartOnMount = true;
          KeepAlive.SuccessfulExit = false;
          ThrottleInterval = 300;
          Nice = 10;
          LowPriorityIO = true;
        };
      };
    };
}
