{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.go ];

  flake.modules.homeManager.go =
    {
      lib,
      config,
      ...
    }:
    let
      pathExtra = ''export PATH="$PATH:$HOME/go/bin"'';
    in
    {
      home.sessionVariables.GOPATH = "${config.home.homeDirectory}/go";

      programs.zsh = {
        envExtra = lib.mkIf config.programs.zsh.enable pathExtra;
        oh-my-zsh.plugins = [ "golang" ];
      };

      programs.bash.bashrcExtra = lib.mkIf config.programs.bash.enable pathExtra;
    };
}
