{ myvars, ... }:
let
  dataDir = "/data/docker/dhp/data";
in
{
  systemd.tmpfiles.rules = [
    "d ${dataDir} 0755 root root -"
  ];

  virtualisation.oci-containers.containers.dhp = {
    image = "registry:3.1@sha256:5632e29d4a6e320ed59c1a137df0eb5180f5902d27f737f7ff0e337b5c4efa04";
    autoStart = true;
    environment.REGISTRY_PROXY_REMOTEURL = "https://registry-1.docker.io";
    volumes = [
      "${dataDir}:/var/lib/registry"
      "${./mirror-config.yaml}:/etc/distribution/config.yml:ro"
      "/etc/localtime:/etc/localtime:ro"
    ];
    networks = [ "homelab" ];
    labels = {
      "homepage.group" = "VPS";
      "homepage.name" = "dhp";
      "homepage.icon" = "docker-moby.svg";
      "homepage.description" = "docker镜像registry";
    };
  };
}
