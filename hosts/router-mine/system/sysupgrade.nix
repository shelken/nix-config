{ lib, options, ... }:
let
  files = lib.concatLists options.uci.files.definitions;
  keptFiles = builtins.filter (file: file.keep or false) files;
in
{
  options.uci.files = lib.mkOption {
    type = lib.types.listOf (
      lib.types.submodule {
        options.keep = lib.mkEnableOption "preserving this file across sysupgrade";
      }
    );
  };

  config.uci.files = [
    {
      path = "/etc/sysupgrade.conf";
      content = lib.concatMapStrings (file: file.path + "\n") keptFiles;
    }
  ];
}
