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
  ];
  text = ''
    export CO_AUTHOR_DEFAULT_EMAIL=${pkgs.lib.escapeShellArg defaultEmail}
    export CO_AUTHOR_SCRIPT=${./co_author.py}
    ${hookBody}
  '';
}
