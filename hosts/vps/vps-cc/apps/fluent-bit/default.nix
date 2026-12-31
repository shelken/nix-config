{ config, myvars, ... }:
let
  address = (import ../_common.nix { inherit myvars; }).bindAddress;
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
    image = "ghcr.io/fluent/fluent-bit:5.2.3@sha256:bb2a1f34f7b63458a65b03b24792010d69e20ed50a45188e31dab4eed7e8a6e2";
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
