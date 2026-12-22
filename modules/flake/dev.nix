{ inputs, lib, ... }:
{
  perSystem =
    { pkgs, system, ... }:
    {
      _module.args.pkgs = lib.mkIf (lib.hasSuffix "-darwin" system) (
        inputs.nixpkgs-darwin.legacyPackages.${system}
      );

      devShells.default = pkgs.mkShellNoCC {
        name = "dots";
        packages = with pkgs; [
          ast-grep
          bashInteractive
          deploy-rs
          nixfmt
          deadnix
          statix
          prettier
          nixos-anywhere
        ];
      };

      formatter = pkgs.nixfmt-tree;
    };
}
