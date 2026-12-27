{ config, ... }:
{
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.homebrew ];

  flake.modules.darwin.homelab =
    { lib, ... }:
    {
      homebrew.onActivation.autoUpdate = lib.mkDefault true;
    };

  flake.modules.darwin.homebrew =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      homebrew_mirror_env = {
        HOMEBREW_PIP_INDEX_URL = "https://pypi.tuna.tsinghua.edu.cn/simple";
        HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS = "1";
      };
    in
    {
      environment.systemPackages = with pkgs; [
        neovim
        git
        gnugrep
      ];

      environment.variables = {
        TERMINFO_DIRS = map (path: path + "/share/terminfo") config.environment.profiles ++ [
          "/usr/share/terminfo"
        ];
        EDITOR = "nvim";
      }
      // homebrew_mirror_env;

      programs.zsh.enable = true;
      environment.shells = [
        pkgs.zsh
      ];

      homebrew = {
        enable = true;

        onActivation = {
          autoUpdate = lib.mkOptionDefault false;
          cleanup = lib.mkDefault "uninstall";
        };

        masApps = { };

        taps = [
          {
            name = "shelken/tap";
            trusted = true;
          }
          {
            name = "nikitabobko/tap";
            trusted = true;
          }
          {
            name = "bigwig-club/brew";
            trusted = true;
          }
        ];

        brews = [
          "just"
          "mas"
          "wget"
          "curl"
          "aria2"
          "xh"
          "m-cli"
          "gnu-sed"
          "gnu-tar"
          "git-trim"
        ];
      };
    };

  flake.modules.homeManager.homebrew =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      envExtra = ''export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"'';
    in
    {
      home.packages = [
        (pkgs.writeShellApplication {
          name = "brew-diff";
          runtimeInputs = with pkgs; [
            gawk
          ];
          text = ''
            if ! brewfile=$(nix path-info /run/current-system --recursive 2>/dev/null | awk '/Brewfile/ && !found { print; found = 1 }') || [[ -z $brewfile ]]; then
              echo "Error: 未在 /run/current-system 中找到 Brewfile" >&2
              exit 1
            fi
            brew bundle cleanup --file="$brewfile"
          '';
        })
      ];
      programs.bash.bashrcExtra = lib.mkIf config.programs.bash.enable envExtra;
      programs.zsh = lib.mkIf config.programs.zsh.enable {
        inherit envExtra;
        initContent = lib.mkBefore ''
          [[ -d /opt/homebrew/share/zsh/site-functions ]] && fpath=(/opt/homebrew/share/zsh/site-functions $fpath)
        '';
      };
    };
}
