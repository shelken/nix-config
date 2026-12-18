{ config, ... }:
let
  dbDir = "/data/docker/fluent-bit/db";
in
{
  systemd.tmpfiles.rules = [
    "d ${dbDir} 0755 root root -"
  ];

  sops.secrets."fluent-bit/victoria-logs-host" = { };

  sops.templates."fluent-bit.env" = {
    content = ''
      VICTORIA_LOGS_HOST=${config.sops.placeholder."fluent-bit/victoria-logs-host"}
    '';
    restartUnits = [ "docker-fluent-bit.service" ];
  };

  virtualisation.oci-containers.containers.fluent-bit = {
    image = "ghcr.io/fluent/fluent-bit:5.2.2@sha256:eea52a2acac36efb36a1c19b14adce3b739ac2fe75aaa1a2cb6947a314db4caa";
    autoStart = true;
    cmd = [
      "-c"
      "/fluent-bit/etc/fluent-bit.yaml"
    ];
    environment = {
      TZ = "Asia/Shanghai";
      VICTORIA_LOGS_PORT = "9428";
      HOSTNAME = "vps-cc";
    };
    environmentFiles = [ config.sops.templates."fluent-bit.env".path ];
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock:ro"
      "/var/log/caddy:/var/log/caddy:ro"
      "${dbDir}:/fluent-bit/db"
      "${./fluent-bit.yaml}:/fluent-bit/etc/fluent-bit.yaml:ro"
    ];
    networks = [ "homelab" ];
  };
}
