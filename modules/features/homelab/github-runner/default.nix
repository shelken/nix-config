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
      home = "/private/var/lib/github-runner";
      volume = "/Volumes/sakamoto-ci";
      data = config.shelken.limaHost.externalDisk;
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
      metrics = "${pkgs.python3}/bin/python3 -I ${./metrics.py}";
      jobCompleted = pkgs.writeShellScript "runner-job-completed.sh" ''
        ${metrics} finish || echo "Runner 观测未完成" >&2
      '';
      jobStarted = pkgs.writeShellScript "runner-job-started.sh" ''
        set -euo pipefail
        workflow=${repo}/.github/workflows/sync-upstream-release.yml@refs/heads/main
        ${builtins.readFile ./job-started.sh}
        ${volumeCheck}
        ${builtins.readFile ./storage.sh}
        ${metrics} start "$PPID" "$root/metrics" || echo "Runner 观测未启动" >&2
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
        export RUNNER_TOOL_CACHE="$root/cache/tools"
        export XDG_CACHE_HOME="$root/cache/xdg"
        export MISE_CACHE_DIR="$root/cache/mise"
        export BUN_INSTALL_CACHE_DIR="$root/cache/bun"
        export UV_CACHE_DIR="$root/cache/uv"
        export CARGO_HOME="$root/cache/cargo"
        export GOCACHE="$root/cache/go-build"
        export GOMODCACHE="$root/cache/go-mod"
        ${builtins.readFile ./runner.sh}
      '';
    in
    {
      users = {
        knownUsers = [ user ];
        knownGroups = [ user ];
        groups.${user}.gid = 533;
        users.${user} = {
          uid = 533;
          gid = config.users.groups.${user}.gid;
          inherit home;
          isHidden = true;
        };
      };

      environment.systemPackages = [ runner ];

      launchd.daemons.github-runner = {
        script = ''
          set -euo pipefail
          exec > >(/usr/bin/logger -t sakamoto-runner) 2>&1
          user=${user}
          data=${lib.escapeShellArg data}
          /usr/bin/install -d -m 700 -o "$user" -g "$user" ${home}
          [[ -d ${lib.escapeShellArg volume} ]] || exit 0
          ${volumeInfo}
          ${builtins.readFile ./prepare-volume.sh}
          [[ -f ${home}/.runner ]] || exit 0
          rules=${./network.pf}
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
