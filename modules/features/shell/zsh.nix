{ config, ... }:
{
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.zsh ];
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.zsh ];

  flake.modules.darwin.zsh =
    { pkgs, ... }:
    {
      programs.zsh.enable = true;
      environment.shells = [ pkgs.zsh ];
    };

  flake.modules.homeManager.zsh =
    {
      pkgs,
      lib,
      config,
      myvars,
      ...
    }:
    let
      zshDotDir = "${config.xdg.configHome}/zsh";
      pathExtra = ''export PATH="$PATH:$HOME/.local/bin"'';
      palette =
        (lib.importJSON "${config.catppuccin.sources.palette}/palette.json")
        .${myvars.catppuccin.flavor}.colors;
      ansiFg = c: "$'\\x1b[38;2;${toString c.rgb.r};${toString c.rgb.g};${toString c.rgb.b}m'";
      fzfTabGroupColors = lib.concatMapStringsSep " " (name: ansiFg palette.${name}) [
        myvars.catppuccin.accent
        "lavender"
        "teal"
        "blue"
        "mauve"
        "peach"
        "green"
        "sky"
        "yellow"
        "sapphire"
        "flamingo"
        "rosewater"
      ];
    in
    {
      home.packages = [ pkgs.zsh-completions ];

      programs.zsh = {
        enable = true;
        dotDir = zshDotDir;
        envExtra = pathExtra;
        # Home Manager 默认早于 oh-my-zsh/fzf-tab 加载；改为 plugins 控制 ZLE 包装顺序。
        autosuggestion.enable = false;
        syntaxHighlighting.enable = true;
        history = {
          size = 30000;
          save = 30000;
          extended = true;
          ignoreAllDups = true;
          append = true;
          share = true;
        };
        oh-my-zsh = {
          enable = true;
          plugins = [
            "sudo"
          ];
          # 禁用 oh-my-zsh 的 self-insert/bracketed-paste magic，避免长输入触发 ZLE 重算烧 CPU。
          extraConfig = ''
            DISABLE_MAGIC_FUNCTIONS=true
          '';
        };
        initContent =
          let
            firstInit = lib.mkBefore ''
              setopt AUTO_CD
              setopt INTERACTIVE_COMMENTS
              setopt HIST_FCNTL_LOCK
              setopt SHARE_HISTORY
              setopt EXTENDED_HISTORY
              unsetopt AUTO_REMOVE_SLASH
            '';
            defaultInit = ''
              bindkey '^f' autosuggest-accept
              zstyle ':completion:*' completer _complete _ignored _files
              zstyle ':completion:*:just:*' sort false
              zstyle ':completion:*:git-checkout:*' sort false
              zstyle ':completion:*:descriptions' format '[%d]'
              zstyle ':completion:*:*:*:*:*' menu no
              zstyle ':fzf-tab:complete:cd:*' fzf-preview 'eza -1 --color=always $realpath'
              zstyle ':fzf-tab:*' switch-group '<' '>'
              zstyle ':fzf-tab:*' query-string prefix first
              zstyle ':fzf-tab:*' group-colors ${fzfTabGroupColors}
            '';
          in
          lib.mkMerge [
            firstInit
            defaultInit
          ];
        plugins = [
          {
            name = "fzf-key-bindings";
            src = pkgs.fzf;
            file = "share/fzf/key-bindings.zsh";
          }
          {
            name = "fzf-tab";
            src = pkgs.zsh-fzf-tab;
            file = "share/fzf-tab/fzf-tab.plugin.zsh";
          }
          {
            name = "zsh-autosuggestions";
            src = pkgs.zsh-autosuggestions;
            file = "share/zsh-autosuggestions/zsh-autosuggestions.zsh";
          }
        ];
      };

    };
}
