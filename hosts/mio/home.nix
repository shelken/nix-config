{ config, mylib, ... }:
{
  sops = {
    defaultSopsFile = mylib.mkSopsFile "hosts/mio.yaml";
    secrets = {
      "wakatime/conf".path = "${config.home.homeDirectory}/.wakatime.cfg";
      "asciinema/install-id".path = "${config.home.homeDirectory}/.config/asciinema/install-id";
    };
  };

  shelken = {
    dotfiles.liveEdit = true;

    backup.backupPaths = [
      "${config.home.homeDirectory}/Code"
    ];
  };
}
