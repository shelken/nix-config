{ lib, ... }@args:
let
  isOverlay = name: type: name != "default.nix" && (type == "directory" || lib.hasSuffix ".nix" name);
  entries = builtins.readDir ./.;
in
map (name: import (./. + "/${name}") args) (
  builtins.filter (name: isOverlay name entries.${name}) (builtins.attrNames entries)
)
