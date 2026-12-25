{ config, lib, ... }:
{
  sops.secrets = {
    "crowdsec/lapi-url" = { };
    "crowdsec/agent-password" = { };
  };

  sops.templates."crowdsec-agent.env" = {
    content = ''
      LOCAL_API_URL=${config.sops.placeholder."crowdsec/lapi-url"}
      AGENT_PASSWORD=${config.sops.placeholder."crowdsec/agent-password"}
    '';
    restartUnits = [ "docker-crowdsec-agent.service" ];
  };

  virtualisation.oci-containers.containers.crowdsec-agent = {
    image = "ghcr.io/crowdsecurity/crowdsec:v1.8.3@sha256:37c8e8120838a18e1e27e1cd175764018143121972f3934ae801129fcc3c3c42";
    autoStart = true;
    environment = {
      TZ = "Asia/Shanghai";
      DISABLE_LOCAL_API = "true";
      AGENT_USERNAME = "vps-cc";
      CROWDSEC_BYPASS_DB_VOLUME_CHECK = "true";
      COLLECTIONS = lib.concatStringsSep "\n" [
        "crowdsecurity/caddy"
        "crowdsecurity/http-cve"
        "crowdsecurity/appsec-virtual-patching"
        "crowdsecurity/appsec-generic-rules"
      ];
    };
    environmentFiles = [ config.sops.templates."crowdsec-agent.env".path ];
    volumes = [
      "${./acquis-all.yaml}:/etc/crowdsec/acquis.d/all.yaml:ro"
      "/var/log/caddy:/var/log/caddy:ro"
    ];
    networks = [ "homelab" ];
    labels = {
      "homepage.group" = "VPS";
      "homepage.name" = "crowdsec";
      "homepage.icon" = "crowdsec.svg";
      "homepage.description" = "安全检测";
    };
  };
}
