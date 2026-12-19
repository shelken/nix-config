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

      system.activationScripts.launchd.text = lib.mkBefore ''
        /usr/bin/install -d -m 700 -o ${user} -g ${user} ${home}
        ${prepare}
      '';
    };
}
