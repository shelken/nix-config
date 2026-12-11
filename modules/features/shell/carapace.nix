{ config, ... }:
{
  flake.modules.homeManager.tui.imports = [ config.flake.modules.homeManager.carapace ];

  flake.modules.homeManager.carapace =
    {
      config,
      lib,
      ...
    }:
    {
      programs.carapace = {
        enable = true;
        # EXTERNAL: carapace 默认 zsh 集成会全量 compdef 覆写所有已有原生补全；改为在 compinit 后仅对未定义命令兜底
        enableZshIntegration = false;
        enableBashIntegration = config.programs.bash.enable;
        enableNushellIntegration = config.programs.nushell.enable;
      };

      programs.zsh.initContent = lib.mkIf config.programs.zsh.enable (
        lib.mkAfter ''
          () {
            emulate -L zsh -o extendedglob
            local script body c
            local -a cmds fallback
            script="$(${lib.getExe config.programs.carapace.package} _carapace zsh)" || return
            [[ $script == *"compdef _carapace_completer "* ]] || return
            body="''${script%compdef _carapace_completer *}"
            cmds=(''${=''${script##*compdef _carapace_completer }})
            eval "$body"
            for c in "''${cmds[@]}"; do
              if [[ -z ''${_comps[$c]} && -z ''${_patcomps[(K)$c]} && -z ''${_postpatcomps[(K)$c]} ]]; then
                fallback+=("$c")
              fi
            done
            (( ''${#fallback} )) && compdef _carapace_completer "''${fallback[@]}"
          }
        ''
      );
    };
}
