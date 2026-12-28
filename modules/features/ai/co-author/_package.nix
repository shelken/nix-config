{
  pkgs,
  defaultEmail ? "hakase@ooooo.space",
}:
let
  gitPkg = if pkgs.stdenv.hostPlatform.isLinux then pkgs.gitMinimal else pkgs.git;
  hookBody = pkgs.lib.removePrefix "#!/bin/sh\n" (builtins.readFile ./hook.sh);
in
pkgs.writeShellApplication {
  name = "agent-co-authored-by-hook";
  runtimeInputs = [
    pkgs.python3
    gitPkg
    pkgs.coreutils
  ];
  text = ''
    export AGENT_CO_AUTHOR_DEFAULT_EMAIL=${pkgs.lib.escapeShellArg defaultEmail}
    export AGENT_CO_AUTHOR_RESOLVER=${pkgs.lib.escapeShellArg "${./resolve_trailer.py}"}
    export AGENT_CO_AUTHOR_PYTHON=${pkgs.lib.escapeShellArg "${pkgs.python3}/bin/python3"}
    export AGENT_CO_AUTHOR_GIT=${pkgs.lib.escapeShellArg "${gitPkg}/bin/git"}
  ''
  + hookBody;
}
