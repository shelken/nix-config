{ config, ... }:
{
  flake.modules.darwin.dev-base.imports = [ config.flake.modules.darwin.mise ];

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
      brewActivation = shell: ''
        if [ -x "${brewMise}" ]; then
          eval "$("${brewMise}" activate ${shell})"
        fi
      '';
    in
    {
      home.packages = lib.optional isDarwin pkgs.usage;

      programs.zsh.initContent = lib.mkIf config.programs.zsh.enable (
        lib.mkMerge [
          (lib.mkBefore ''
            # mise 的 shim 目录全局共用一份，但版本声明是项目级的。
            # oh-my-zsh 的 fluxcd/kubectl 等插件在加载时探测命令，项目外调用会命中
            # 孤儿 shim 并报 "No version is set for shim"。此处先剔除，插件即跳过。
            path=(''${path:#''${HOME}/.local/share/mise/shims})
          '')
          (lib.mkIf isDarwin (brewActivation "zsh"))
        ]
      );
      programs.bash.initExtra = lib.mkIf (config.programs.bash.enable && isDarwin) (
        brewActivation "bash"
      );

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
        };
      };
    };
}
