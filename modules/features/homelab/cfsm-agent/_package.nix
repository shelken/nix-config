{ pkgs }:
let
  sources = {
    x86_64-linux = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.6/cf-probe-linux-amd64";
      sha256 = "c5d0887c1fb69e53bc783915dc261544d018d38686b5a265c00a15906402eaf4";
    };
    aarch64-linux = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.6/cf-probe-linux-arm64";
      sha256 = "d9088d56c3ff59e3e1cd11a8f2e21834e48beb02a82754f1093ff4c43742ea85";
    };
    aarch64-darwin = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.6/cf-probe-darwin-arm64";
      sha256 = "3dee6b88d37463cab42b953c420e8fee9c0efa0351e0434850d2010c03e3cdf4";
    };
    x86_64-darwin = {
      url = "https://github.com/huilang-me/cfsm-agent/releases/download/v1.1.6/cf-probe-darwin-amd64";
      sha256 = "98f65dd37b756a4080e1bcfb4aa75301cc93fc403774bcc38186264341754227";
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
