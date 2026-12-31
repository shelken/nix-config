{
  inputs,
  lib,
  mylib,
  myvars,
  secretVars,
  hosts,
  ...
}:
let
  nuciVersion = (lib.importTOML "${inputs.openwrt-nix}/Cargo.toml").package.version;
  openwrtHosts = lib.filterAttrs (_: host: host.type == "openwrt") hosts;
in
{
  flake.modules.homeManager.openwrt =
    { config, ... }:
    {
      assertions = [
        {
          assertion = config.shelken.secrets.enable;
          message = "openwrt: 需要主机启用 secrets（sops 解密路由器机密依赖本机 age 密钥）";
        }
      ];

      programs.mise.globalConfig.tools."github:lonerOrz/openwrt-nix" = nuciVersion;
    };

  flake.modules.nixos.openwrt-builder =
    { config, pkgs, ... }:
    let
      runner = pkgs.writeShellScript "openwrt-imagebuild-runner" (
        builtins.readFile ./imagebuild-remote.sh
      );

      buildFHSEnv = pkgs.buildFHSEnv.override {
        callPackage = pkgs.newScope {
          pkgs = pkgs // {
            glibcLocales = config.i18n.glibcLocales;
          };
        };
      };

      openwrtImagebuild = buildFHSEnv {
        name = "openwrt-imagebuild";
        targetPkgs =
          p: with p; [
            bash
            bzip2
            coreutils
            curl
            diffutils
            file
            findutils
            gawk
            gnugrep
            gnumake
            gnupatch
            gnused
            gnutar
            gzip
            jq
            perl
            python3
            rsync
            unzip
            util-linux
            wget
            which
            xz
            zlib
            zstd
          ];
        runScript = "${runner}";
      };
    in
    {
      assertions = [
        {
          assertion = pkgs.stdenv.hostPlatform.isx86_64;
          message = "openwrt-builder: ImmortalWrt 官方 ImageBuilder 仅提供 x86_64-linux 二进制，当前平台不支持";
        }
      ];

      environment.systemPackages = [ openwrtImagebuild ];

      systemd.tmpfiles.rules = [
        "d /var/cache/openwrt-imagebuilder 0755 root root -"
        "d /var/cache/openwrt-imagebuilder/tarballs 0755 root root 90d"
        "d /var/cache/openwrt-imagebuilder/dl 0755 root root 30d"
        "d /var/cache/openwrt-imagebuilder/extra 0755 root root 90d"
        "d /var/cache/openwrt-imagebuilder/out 0755 root root 7d"
      ];
    };

  perSystem =
    { pkgs, ... }:
    let
      uci = pkgs.callPackage "${inputs.openwrt-nix}/nix" { };
    in
    {
      packages =
        lib.mapAttrs' (
          name: host:
          lib.nameValuePair "${name}-uci" (
            (uci.writeUci {
              imports = host.uci-modules ++ [
                {
                  _module.args = {
                    inherit inputs myvars secretVars;
                  };
                }
              ];
            }).json.overrideAttrs
              (old: {
                passthru = (old.passthru or { }) // {
                  sopsFile = mylib.mkSopsFile "hosts/${name}.yaml";
                };
              })
          )
        ) openwrtHosts
        // lib.mapAttrs' (
          name: host:
          let
            fw = host.firmware;
            extraPackages = fw.extraPackages or [ ];
            validExtraPackages = builtins.all (
              p:
              builtins.isAttrs p
              && builtins.isString (p.name or null)
              && builtins.match "[A-Za-z0-9._+-]+" p.name != null
              && builtins.isString (p.url or null)
              && builtins.match "https://.*" p.url != null
              && builtins.isString (p.sha256 or null)
              && builtins.match "[0-9a-f]{64}" p.sha256 != null
            ) extraPackages;
            targetSlug = lib.replaceStrings [ "/" ] [ "-" ] fw.target;
            baseUrl = "https://downloads.immortalwrt.org/releases/${fw.version}/targets/${fw.target}";
            tarball = "immortalwrt-imagebuilder-${fw.version}-${targetSlug}.Linux-x86_64.tar.zst";
          in
          assert lib.assertMsg validExtraPackages
            "${name}-firmware: extraPackages 每项须含合法 name、https url 与 64 位小写 sha256";
          lib.nameValuePair "${name}-firmware" (
            (pkgs.writeText "${name}-firmware.json" (builtins.toJSON fw)).overrideAttrs {
              passthru.imagebuilder = {
                inherit tarball;
                url = "${baseUrl}/${tarball}";
                sha256sumsUrl = "${baseUrl}/sha256sums";
              };
            }
          )
        ) (lib.filterAttrs (_: host: host ? firmware) openwrtHosts);
    };
}
