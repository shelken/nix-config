{ pkgs }:
let
  # renovate: datasource=github-releases depName=huilang-me/cfsm-agent
  version = "1.1.4";
  sources = {
    x86_64-linux = {
      asset = "cf-probe-linux-amd64";
      hash = "sha256-snpWkEw5+hzGY1V5aP1XjtJSAKJ7ayBHsSZ2P8OIvGM=";
    };
    aarch64-linux = {
      asset = "cf-probe-linux-arm64";
      hash = "sha256-xWOKUXHJESdto2hTAMayqELssXMyx8RwPTVqWA2pfEc=";
    };
    aarch64-darwin = {
      asset = "cf-probe-darwin-arm64";
      hash = "sha256-8jKMmYRU2jrtXf/PolFT+gp2lULMdismbijkUmWQWSo=";
    };
    x86_64-darwin = {
      asset = "cf-probe-darwin-amd64";
      hash = "sha256-sPaMWoD3/izEWd/3WyLAow2gozjP/+4bM2UqGm+fuUY=";
    };
  };
  system = pkgs.stdenv.hostPlatform.system;
  source = sources.${system} or (throw "cfsm-agent: unsupported system ${system}");
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "cfsm-agent";
  inherit version;

  src = pkgs.fetchurl {
    url = "https://github.com/huilang-me/cfsm-agent/releases/download/v${version}/${source.asset}";
    inherit (source) hash;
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
