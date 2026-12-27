{ config, ... }:
let
  # renovate: datasource=github-releases depName=rust-lang/rust
  rustVersion = "1.101";
in
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.rust ];

  flake.modules.homeManager.rust =
    {
      lib,
      config,
      ...
    }:
    let
      pathExtra = ''export PATH="$PATH:$HOME/.cargo/bin"'';
    in
    {
      programs.zsh.envExtra = lib.mkIf config.programs.zsh.enable pathExtra;
      programs.bash.bashrcExtra = lib.mkIf config.programs.bash.enable pathExtra;

      programs.mise.globalConfig.tools = {
        rust = {
          version = rustVersion;
          mr_boxington = true;
          components = "rust-analyzer";
        };
        # renovate: datasource=github-releases depName=jdx/mr-boxington
        mr-boxington = "2.0";
      };
    };
}
