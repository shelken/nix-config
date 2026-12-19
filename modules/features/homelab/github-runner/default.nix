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
      volumeCheck = ''
        volume=${lib.escapeShellArg volume}
        root="$volume/runner"
        ${builtins.readFile ./check-volume.sh}
      '';
      jobStarted = pkgs.writeShellScript "runner-job-started.sh" ''
        set -euo pipefail
        workflow=${repo}/.github/workflows/sync-upstream-release.yml@refs/heads/main
        ${builtins.readFile ./job-started.sh}
        ${volumeCheck}
        ${builtins.readFile ./storage.sh}
      '';
      runner = pkgs.writeShellScriptBin "sakamoto-runner" ''
        set -euo pipefail
        export HOME=${home}
        export PATH=${
          lib.makeBinPath [
            pkgs.bash
            pkgs.gh
            pkgs.jq
            pkgs.swiftlint
          ]
        }:/usr/bin:/bin:/usr/sbin:/sbin
        export ACTIONS_RUNNER_HOOK_JOB_STARTED=${jobStarted}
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
        export CI_DERIVED_DATA_PATH="$root/cache/xcode"
        export CI_SWIFTPM_CACHE_PATH="$root/cache/swiftpm"
        ${builtins.readFile ./runner.sh}
      '';
      prepare = pkgs.writeShellScript "prepare-runner-volume" ''
        set -euo pipefail
        volume=${lib.escapeShellArg volume}
        data=${lib.escapeShellArg data}
        user=${user}
        ${builtins.readFile ./prepare-volume.sh}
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
          [[ -f ${home}/.runner ]] || exit 0
          exec > >(/usr/bin/logger -t sakamoto-runner) 2>&1
          if ! /sbin/pfctl -s info | /usr/bin/grep 'Status: Enabled' >/dev/null ||
             ! /sbin/pfctl -sr | /usr/bin/grep -F 'anchor "com.apple/*"' >/dev/null; then
            echo "PF 或默认锚点不可用，拒绝启动 Runner"
            exit 1
          fi
          /sbin/pfctl -a com.apple/sakamoto-ci -f ${./network.pf}
          exec /usr/bin/sudo -n -H -u ${user} -- ${runner}/bin/sakamoto-runner listen
        '';
        serviceConfig = {
          RunAtLoad = true;
          StartOnMount = true;
          StartInterval = 300;
          Nice = 10;
          LowPriorityIO = true;
        };
      };

      system.activationScripts.launchd.text = lib.mkBefore ''
        /usr/bin/install -d -m 700 -o ${user} -g ${user} ${home}
        ${prepare}
      '';
    };
}
