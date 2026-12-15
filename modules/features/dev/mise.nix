{ config, ... }:
let
  # renovate: datasource=github-releases depName=rust-lang/rust
  rustVersion = "1.100";
in
{
  flake.modules.darwin.gui.imports = [ config.flake.modules.darwin.mise ];
  flake.modules.nixos.gui.imports = [ config.flake.modules.nixos.mise ];

  flake.modules.darwin.mise.homebrew.brews = [ "mise" ];

  flake.modules.homeManager.mise =
    {
      lib,
      config,
      pkgs,
      osConfig ? { },
      ...
    }:
    let
      isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
      brewMise = "${osConfig.homebrew.prefix or "/opt/homebrew"}/bin/mise";
      pathExtra = ''export PATH="$PATH:$HOME/.cargo/bin"'';
      brewActivation = shell: ''
        if [ -x "${brewMise}" ]; then
          eval "$("${brewMise}" activate ${shell})"
        fi
      '';
    in
    {
      home.packages = lib.optional isDarwin pkgs.usage;

      programs.zsh = {
        envExtra = lib.mkIf config.programs.zsh.enable pathExtra;
        initContent = lib.mkIf (config.programs.zsh.enable && isDarwin) (brewActivation "zsh");
      };
      programs.bash = {
        bashrcExtra = lib.mkIf config.programs.bash.enable pathExtra;
        initExtra = lib.mkIf (config.programs.bash.enable && isDarwin) (brewActivation "bash");
      };

      programs.mise = {
        enable = true;
        package = lib.mkIf isDarwin null;
        enableZshIntegration = config.programs.zsh.enable && !isDarwin;
        enableBashIntegration = config.programs.bash.enable && !isDarwin;
        enableFishIntegration = config.programs.fish.enable && !isDarwin;
        enableNushellIntegration = config.programs.nushell.enable && !isDarwin;

        globalConfig = {
          settings.activate_aggressive = true;
          # 不把全局 shims 目录放进 PATH。shim 全局共用一份，版本声明却是项目级的，
          # 项目外的调用会命中孤儿 shim 报 "No version is set for shim"。
          settings.activate_shims = false;
          tools = {
            # renovate: datasource=github-releases depName=yt-dlp/yt-dlp
            yt-dlp = "2026.12";
            rust = {
              version = rustVersion;
              mr_boxington = true;
              components = "rust-analyzer";
            };
            # renovate: datasource=github-releases depName=jdx/mr-boxington
            mr-boxington = "2.0";
          };
        };
      };
    };
}
