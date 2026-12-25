{ config, myvars, ... }:
let
  address = myvars.networking.hostAddress."vps-cc-ts".address;
  dbDir = "/data/docker/fluent-bit/db";
  storageDir = "/data/docker/fluent-bit/storage";
in
{
  systemd.tmpfiles.rules = [
    "d ${dbDir} 0755 root root -"
    "d ${storageDir} 0755 root root -"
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
    ports = [ "${address}:2020:2020/tcp" ];
    volumes = [
      "/var/log/caddy:/var/log/caddy:ro"
      "${dbDir}:/fluent-bit/db"
      "${storageDir}:/fluent-bit/storage"
      "${./fluent-bit.yaml}:/fluent-bit/etc/fluent-bit.yaml:ro"
    ];
    networks = [ "homelab" ];
  };
}
