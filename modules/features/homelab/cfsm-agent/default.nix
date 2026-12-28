{ config, ... }:
let
  mkCfProbe = pkgs: import ./_package.nix { inherit pkgs; };
  mkWrapper =
    pkgs:
    import ./_wrapper.nix {
      inherit pkgs;
      cfProbe = mkCfProbe pkgs;
    };
  mkWorkerUrl = secretVars: "https://nodes.${secretVars.mainDomain}/update";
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
      secretVars,
      ...
    }:
    let
      hostName = config.networking.hostName;
      cfsmSecrets = mylib.mkSopsFile "cfsm.yaml";
      wrapper = mkWrapper pkgs;
      workerUrl = mkWorkerUrl secretVars;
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
      // lib.optionalAttrs (options ? shelken.impermanence) {
        shelken.impermanence.directories = [ "/var/lib/private/cf-probe" ];
      }
      // lib.optionalAttrs (options ? sops) {
        sops.secrets = {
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
              "api-secret:${config.sops.secrets."cfsm/api_secret".path}"
              "server-id:${config.sops.secrets."cfsm/servers/${hostName}".path}"
            ];
            ExecStart = "${wrapper}/bin/cf-probe-start %S/cf-probe ${workerUrl} %d/api-secret %d/server-id";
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
      secretVars,
      ...
    }:
    let
      hostName = osConfig.networking.hostName;
      cfsmSecrets = mylib.mkSopsFile "cfsm.yaml";
      wrapper = mkWrapper pkgs;
      workerUrl = mkWorkerUrl secretVars;
      serverSecretKey = "cfsm/servers/${hostName}";
    in
    lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && config.shelken.secrets.enable) {
      sops.secrets = {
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
            workerUrl
            config.sops.secrets."cfsm/api_secret".path
            config.sops.secrets.${serverSecretKey}.path
          ];
          KeepAlive = true;
          ThrottleInterval = 10;
        };
      };
    };
}
