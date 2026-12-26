{ ... }:
let
  serverUrl = "https://niks3.int.ooooo.space";
  socketPath = "/run/niks3/upload-to-cache.sock";
in
{
  # EXTERNAL: 上游 Mic92/niks3 的 nixosModules.niks3-auto-upload 需新增 flake input 才能引用，nixpkgs 的 niks3 包已包含 niks3-hook，故按上游模块同等接线自维护，避免多一个 input 与 lock 节点
  flake.modules.nixos.nix-niks3-upload =
    {
      config,
      lib,
      mylib,
      pkgs,
      ...
    }:
    let
      postBuildHook = pkgs.writeShellScript "niks3-post-build-hook" ''
        [ -n "''${DRV_PATH:-}" ] && [ -f "$DRV_PATH" ] || exit 0
        ${config.nix.package}/bin/nix --extra-experimental-features nix-command derivation show "$DRV_PATH" 2>/dev/null \
          | ${lib.getExe pkgs.jq} -e '
              ((.derivations // .) | to_entries[0].value | (.env // {}) + (.structuredAttrs // {})) as $a |
              ($a.allowSubstitutes | . != false and . != "" and . != "0") and
              ($a.preferLocalBuild | . != true and . != "1") and
              (($a.outputHash // "") == "") and
              (($a.buildCommand // "") == "") and
              (
                (($a.stdenv // "") | test("stdenv-(linux|darwin)") and (test("-no-cc") | not)) or
                (([$a.nativeBuildInputs, $a.depsBuildBuild, $a.depsBuildTarget] | flatten | map(tostring) | join(" "))
                  | test("(rustc|cargo|go|ghc|swift|zig|gcc|clang|nodejs|openjdk|jdk|cmake|meson|ninja)(-wrapper|-wrapped)?-[0-9]"))
              )
            ' >/dev/null || exit 0
        exec ${lib.getExe' pkgs.niks3 "niks3-hook"} send --socket ${socketPath} "$@"
      '';
    in
    {
      sops.secrets."niks3/api-token" = {
        sopsFile = mylib.mkSopsFile "niks3.yaml";
        restartUnits = [ "niks3-auto-upload.service" ];
      };

      nix.settings.post-build-hook = toString postBuildHook;

      systemd.sockets.niks3-auto-upload = {
        description = "niks3 auto-upload socket";
        wantedBy = [ "sockets.target" ];
        socketConfig = {
          ListenStream = socketPath;
          SocketUser = "root";
          SocketGroup = "nixbld";
          SocketMode = "0660";
          RemoveOnStop = true;
        };
      };

      systemd.services.niks3-auto-upload = {
        description = "niks3 auto-upload daemon";
        after = [ "network.target" ];
        requires = [ "niks3-auto-upload.socket" ];
        path = [ config.nix.package ];
        environment = {
          XDG_CACHE_HOME = "%C/niks3-hook";
          NIX_REMOTE = "daemon";
        };
        serviceConfig = {
          Type = "simple";
          ExecStart = lib.concatStringsSep " " [
            (lib.getExe' pkgs.niks3 "niks3-hook")
            "serve"
            "--server-url"
            serverUrl
            "--auth-token-path"
            "%d/auth-token"
            "--socket"
            socketPath
            "--db-path"
            "/var/lib/niks3-hook/upload-queue.db"
          ];
          Restart = "on-failure";
          RestartSec = "5s";
          DynamicUser = true;
          StateDirectory = "niks3-hook";
          CacheDirectory = "niks3-hook";
          LoadCredential = [
            "auth-token:${config.sops.secrets."niks3/api-token".path}"
          ];
          NoNewPrivileges = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ProtectControlGroups = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          RemoveIPC = true;
          LockPersonality = true;
          SystemCallFilter = [
            "@system-service"
            "~@privileged"
          ];
          SystemCallArchitectures = "native";
        };
      };
    };

  flake.modules.homeManager.nix-niks3 =
    {
      config,
      mylib,
      pkgs,
      ...
    }:
    {
      home.packages = [ pkgs.niks3 ];
      home.sessionVariables.NIKS3_SERVER_URL = serverUrl;
      sops.secrets."niks3/api-token" = {
        sopsFile = mylib.mkSopsFile "niks3.yaml";
        path = "${config.xdg.configHome}/niks3/auth-token";
      };
    };
}
