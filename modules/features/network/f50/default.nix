{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.f50 ];

  flake.modules.homeManager.f50 =
    { pkgs, ... }:
    let
      f50 = pkgs.writeShellApplication {
        name = "f50";
        runtimeInputs = [
          pkgs._1password-cli
          pkgs.coreutils
          pkgs.gawk
          pkgs.gnugrep
          pkgs.gnused
          pkgs.gum
          pkgs.wget
        ];
        text = ''
          want_help=0
          has_host=0
          has_password=0
          for arg in "$@"; do
            case "$arg" in
              help | --help | -h) want_help=1 ;;
              --host) has_host=1 ;;
              --password) has_password=1 ;;
            esac
          done

          if [[ "$want_help" -eq 0 ]]; then
            if [[ "$has_host" -eq 0 && -z "''${ZTE_HOST:-}" ]]; then
              export ZTE_HOST="router-f50.lan"
            fi
            if [[ "$has_password" -eq 0 && -z "''${ZTE_PASSWORD:-}" ]]; then
              if ! password=$(env -u OP_SERVICE_ACCOUNT_TOKEN op read "op://Projects/nix-config/f50-password") || [[ -z "$password" ]]; then
                echo "无法从 1Password 读取 op://Projects/nix-config/f50-password（请确认条目已创建且 1Password 桌面 App 已解锁）" >&2
                exit 1
              fi
              export ZTE_PASSWORD="$password"
            fi
          fi

          exec sh ${./f50-cli.sh} "$@"
        '';
      };
    in
    {
      home.packages = [ f50 ];
    };
}
