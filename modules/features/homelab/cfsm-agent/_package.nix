{ pkgs }:
let
  sources = {
    x86_64-linux = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.5/cf-probe-linux-amd64";
      sha256 = "dd58df75253989c5f70cda7c88d9d8db8fee633c49fe8a9393c664cc56c007fd";
    };
    aarch64-linux = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.5/cf-probe-linux-arm64";
      sha256 = "b20f540b57fa9b4b66853b43c12166664f5ddaf5a3218f8f47203ad56b7da6ee";
    };
    aarch64-darwin = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.5/cf-probe-darwin-arm64";
      sha256 = "b26e49049bd32c20bbcafc5abc61fdd4dc7119de1e7cf4c203b5f78fa2749f32";
    };
    x86_64-darwin = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.5/cf-probe-darwin-amd64";
      sha256 = "4a4a6efd214c788d2c3b764e7b7ef9e0f6dcf37575040f8eb44e1623c99b8a5f";
    };
  };
  system = pkgs.stdenv.hostPlatform.system;
  source = sources.${system} or (throw "cfsm-agent: unsupported system ${system}");
  version = pkgs.lib.removePrefix "v" (builtins.baseNameOf (builtins.dirOf source.url));
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "cfsm-agent";
  inherit version;

  src = pkgs.fetchurl {
    inherit (source) url sha256;
  };

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 "$src" "$out/bin/cf-probe"
    runHook postInstall
  '';
}
