{
  pkgs,
  owner,
  footerOwners ? [ owner ],
}:
let
  wrapper = pkgs.writeShellApplication {
    name = "gh";
    runtimeInputs = [
      pkgs.gh
      pkgs.jq
    ];
    text = ''
      AGENT_GH_OWNER=${pkgs.lib.escapeShellArg owner}
      AGENT_GH_FOOTER_OWNERS=${pkgs.lib.escapeShellArg (builtins.concatStringsSep "," footerOwners)}
    ''
    + builtins.readFile ./agent-gh.sh;
  };
in
pkgs.symlinkJoin {
  name = "gh-${pkgs.gh.version}";
  paths = [
    wrapper
    pkgs.gh
  ];
  meta.mainProgram = "gh";
}
