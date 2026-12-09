{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin."1password" ];

  flake.modules.darwin."1password".homebrew.casks = [ "1password" ];

  flake.modules.homeManager."1password" =
    { config, ... }:
    let
      agentSocket = "${config.home.homeDirectory}/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock";
    in
    {
      services.ssh-agent.enable = false;

      home.sessionVariables.SSH_AUTH_SOCK = agentSocket;

      programs.ssh.settings."*".IdentityAgent = ''"${agentSocket}"'';

      xdg.configFile."1Password/ssh/agent.toml".text = ''
        [[ssh-keys]]
        item = "ssh-ooooo"
        vault = "Secrets"
      '';
    };
}
