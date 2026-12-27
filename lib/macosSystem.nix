{
  inputs,
  mylib,
  darwin-modules,
  home-modules ? [ ],
  myvars,
  system,
  specialArgs,
  name ? null,
  ...
}:
let
  inherit (inputs) home-manager nix-darwin nixpkgs-darwin;
in
nix-darwin.lib.darwinSystem {
  inherit system specialArgs;
  modules = darwin-modules ++ [
    (
      { config, lib, ... }:
      {
        networking.hostName = lib.mkIf (name != null) (lib.mkDefault name);
        networking.computerName = lib.mkDefault config.networking.hostName;
        system.defaults.smb.NetBIOSName = lib.mkDefault config.networking.hostName;
      }
    )
    {
      nixpkgs.pkgs = import nixpkgs-darwin {
        inherit system;
        config.allowUnfree = true;
      };
    }
    home-manager.darwinModules.home-manager
    (mylib.mkHomeManagerModule { inherit myvars specialArgs home-modules; })
  ];
}
