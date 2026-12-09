{ config, ... }:
{
  flake.modules.homeManager.core.imports = [ config.flake.modules.homeManager.ssh ];
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.openssh ];

  flake.modules.homeManager.ssh =
    {
      config,
      lib,
      myvars,
      pkgs,
      ...
    }:
    {
      # macOS 自带 agent 的 socket 路径只有 GUI 会话知道，SSH 登录进来的会话找不到；
      # 这里起一个路径可推导的 agent，本地与远程会话共用同一份已解锁的钥匙
      services.ssh-agent.enable = lib.mkDefault pkgs.stdenv.hostPlatform.isDarwin;

      programs.zsh.oh-my-zsh.plugins = [ "ssh" ];

      programs.ssh = {
        enable = true;
        enableDefaultConfig = false;
        settings = {
          "*" = lib.mkMerge [
            {
              forwardAgent = false;
              SetEnv = {
                TERM = "xterm-256color";
              };
            }
            (lib.mkIf config.services.ssh-agent.enable {
              addKeysToAgent = "8h";
              UseKeychain = "yes";
            })
          ];
        };
        extraConfig = ''
          Host github.com
            User git
            HostName ssh.github.com
            Port 443
          ${myvars.networking.ssh.extraConfig}
        '';
        includes = [
          "~/.ssh/specific"
        ];
      };
    };

  flake.modules.nixos.openssh = {
    services.openssh = {
      enable = true;
      settings = {
        PermitRootLogin = "prohibit-password";
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
      };
      openFirewall = true;
    };

    environment.enableAllTerminfo = true;
  };
}
