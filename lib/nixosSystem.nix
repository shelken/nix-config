{
  inputs,
  mylib,
  system,
  specialArgs,
  nixos-modules,
  home-modules ? [ ],
  myvars,
  withHomeManager ? true,
  name ? null,
  ...
}:
let
  inherit (inputs) nixpkgs home-manager;
in
nixpkgs.lib.nixosSystem {
  inherit system specialArgs;
  modules =
    nixos-modules
    ++ nixpkgs.lib.optionals (name != null) [
      { networking.hostName = nixpkgs.lib.mkDefault name; }
    ]
    ++ [ home-manager.nixosModules.home-manager ]
    ++ nixpkgs.lib.optionals withHomeManager [
      (mylib.mkHomeManagerModule { inherit myvars specialArgs home-modules; })
    ];
}
