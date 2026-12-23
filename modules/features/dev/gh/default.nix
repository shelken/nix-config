{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.gh-auth ];

  flake.modules.homeManager.tui.imports = [
    config.flake.modules.homeManager.gh
    config.flake.modules.homeManager.gh-dash
  ];

  flake.modules.homeManager.gh =
    {
      config,
      lib,
      pkgs,
      myvars,
      ...
    }:
    {
      options.shelken.dev.gh.footerOwners = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ myvars.username ];
        description = "在已切为 agent 身份的目标仓库（当前仅 AGENT_GH_OWNER）内允许追加来源小字 footer 的 owner 列表，空列表表示关闭，\"*\" 表示匹配全部已路由目标仓库（不会扩大 agent 身份切换范围）";
      };

      config = {
        shelken.dev.tools.gh.package =
          pkgs:
          import ./_package.nix {
            inherit pkgs;
            owner = myvars.username;
            footerOwners = config.shelken.dev.gh.footerOwners;
          };
        home.packages =
          (with pkgs; [
            gh-markdown-preview
            gh-stack
          ])
          ++ [
            (pkgs.writeShellApplication {
              name = "gh-fetch";
              runtimeInputs = with pkgs; [
                gh
                curl
                git
                coreutils
              ];
              text = builtins.readFile ./gh-fetch.sh;
            })
          ];
        programs.git.settings.credential = {
          # 加空白是先清除system定义的osxkeychain
          "https://github.com" = {
            helper = [
              ""
              "!${pkgs.gh}/bin/gh auth git-credential"
            ];
          };
        };
      };
    };

  flake.modules.homeManager.gh-dash = {
    programs.gh-dash.enable = true;
    programs.gh-dash.settings = {
      prSections = [
        {
          title = "Pull Requests";
          filters = "is:open";
        }
        {
          title = "My Pull Requests";
          filters = "is:open author:@me";
        }
        {
          title = "Needs My Review";
          filters = "is:open review-requested:@me";
        }
        {
          title = "Involved";
          filters = "is:open involves:@me -author:@me";
        }
      ];
      keybindings.universal = [
        {
          key = "pgup";
          builtin = "pageUp";
        }
        {
          key = "pgdown";
          builtin = "pageDown";
        }
      ];
    };
  };

  flake.modules.homeManager.gh-auth =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = config.shelken.secrets.enable;
              message = "gh-auth: 需要主机启用 secrets (shelken.secrets.enable = true)";
            }
          ];
          home.packages = [
            (pkgs.writeShellApplication {
              name = "gh-admin";
              runtimeInputs = with pkgs; [
                gh
                _1password-cli
              ];
              text = ''
                if ! token=$(env -u OP_SERVICE_ACCOUNT_TOKEN op read "op://Secrets/github-token/credential") || [[ -z "$token" ]]; then
                  echo "gh-admin: 读取高权 GitHub token 失败" >&2
                  exit 1
                fi
                GH_TOKEN="$token" exec gh "$@"
              '';
            })
          ];
        }
        (lib.mkIf config.shelken.secrets.enable {
          sops.secrets."github/cli-token" = { };
          sops.templates."gh-hosts.yml" = {
            path = "${config.home.homeDirectory}/.config/gh/hosts.yml";
            content = ''
              github.com:
                  user: ${config.home.username}
                  oauth_token: ${config.sops.placeholder."github/cli-token"}
                  git_protocol: ssh
            '';
            mode = "0600";
          };
          # EXTERNAL: github: fetcher 拉私有 secrets 输入时由 nix 本体用 access-tokens 鉴权，不再 exec git 走 credential helper；token 复用 cli-token，经 sops 模板落盘而非手写 nix.conf
          sops.templates."nix-access-tokens.conf" = {
            path = "${config.home.homeDirectory}/.config/nix/access-tokens.conf";
            content = "access-tokens = github.com=${config.sops.placeholder."github/cli-token"}\n";
            mode = "0600";
          };
          home.file.".config/nix/nix.conf".text = lib.mkAfter "!include access-tokens.conf\n";
        })
      ];
    };
}
