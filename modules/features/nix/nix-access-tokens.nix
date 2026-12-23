{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.nix-access-tokens ];

  flake.modules.homeManager.nix-access-tokens =
    {
      config,
      lib,
      ...
    }:
    {
      config = lib.mkIf config.shelken.secrets.enable {
        sops.secrets."github/cli-token" = { };
        sops.templates."nix-access-tokens.conf" = {
          path = "${config.home.homeDirectory}/.config/nix/access-tokens.conf";
          content = "extra-access-tokens = github.com=${config.sops.placeholder."github/cli-token"}\n";
          mode = "0600";
        };
        home.file.".config/nix/nix.conf".text = lib.mkAfter "!include access-tokens.conf\n";
      };
    };
}
