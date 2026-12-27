{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.utilities ];

  flake.modules.darwin.utilities = {
    homebrew.casks = [
      "stats"
      "appcleaner"
      "the-unarchiver"
    ];

    system.defaults.CustomUserPreferences."eu.exelban.Stats" = {
      Network_state = true;
    };
  };
}
