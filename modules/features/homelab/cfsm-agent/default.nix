{ config, ... }:
let
  mkCfProbe = pkgs: import ./_package.nix { inherit pkgs; };
  mkWrapper =
    pkgs:
    import ./_wrapper.nix {
      inherit pkgs;
      cfProbe = mkCfProbe pkgs;
    };
in
{
  flake.modules.darwin.homelab.imports = [ config.flake.modules.darwin.cfsm-agent ];
  flake.modules.nixos.vps.imports = [ config.flake.modules.nixos.cfsm-agent ];

  flake.modules.nixos.cfsm-agent =
    {
      config,
      lib,
      options,
      pkgs,
      mylib,
      ...
    }:
    let
      hostName = config.networking.hostName;
      cfsmSecrets = mylib.mkSopsFile "cfsm.yaml";
      wrapper = mkWrapper pkgs;
    in
    {
      config = {
        assertions = [
          {
            assertion = options ? sops;
            message = "cfsm-agent: 必须导入 self.modules.nixos.sops 以解密 CF-Server-Monitor 上报凭证";
          }
        ];
      }
      // lib.optionalAttrs (options ? sops) {
        sops.secrets = {
          "cfsm/worker_url" = {
            sopsFile = cfsmSecrets;
            restartUnits = [ "cf-probe.service" ];
          };
          "cfsm/api_secret" = {
            sopsFile = cfsmSecrets;
            restartUnits = [ "cf-probe.service" ];
          };
          "cfsm/servers/${hostName}" = {
            sopsFile = cfsmSecrets;
            restartUnits = [ "cf-probe.service" ];
          };
        };

        systemd.services.cf-probe = {
          description = "CF-Server-Monitor agent";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            DynamicUser = true;
            StateDirectory = "cf-probe";
            LoadCredential = [
              "worker-url:${config.sops.secrets."cfsm/worker_url".path}"
              "api-secret:${config.sops.secrets."cfsm/api_secret".path}"
              "server-id:${config.sops.secrets."cfsm/servers/${hostName}".path}"
            ];
            ExecStart = "${wrapper}/bin/cf-probe-start %S/cf-probe %d/worker-url %d/api-secret %d/server-id";
            Restart = "always";
            RestartSec = "5s";
          };
        };
      };
    };

  flake.modules.darwin.cfsm-agent =
    { config, ... }:
    {
      assertions = [
        {
          assertion = config.shelken.secrets.enable;
          message = "cfsm-agent: 必须开启 shelken.secrets.enable 以解密 CF-Server-Monitor 上报凭证";
        }
      ];
    };

  flake.modules.homeManager.cfsm-agent =
    {
      config,
      lib,
      pkgs,
      mylib,
      osConfig,
      ...
    }:
    let
      hostName = osConfig.networking.hostName;
      cfsmSecrets = mylib.mkSopsFile "cfsm.yaml";
      wrapper = mkWrapper pkgs;
      serverSecretKey = "cfsm/servers/${hostName}";
    in
    lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && config.shelken.secrets.enable) {
      sops.secrets = {
        "cfsm/worker_url" = {
          sopsFile = cfsmSecrets;
        };
        "cfsm/api_secret" = {
          sopsFile = cfsmSecrets;
        };
        "${serverSecretKey}" = {
          sopsFile = cfsmSecrets;
        };
      };

      launchd.agents.cf-probe = mylib.mkLaunchCommand {
        name = "cf-probe";
        commandFile = "${wrapper}/bin/cf-probe-start";
        config = {
          ProgramArguments = [
            "${wrapper}/bin/cf-probe-start"
            "${config.home.homeDirectory}/.cf-probe"
            config.sops.secrets."cfsm/worker_url".path
            config.sops.secrets."cfsm/api_secret".path
            config.sops.secrets.${serverSecretKey}.path
          ];
          KeepAlive = true;
          ThrottleInterval = 10;
        };
      };
    };
}
