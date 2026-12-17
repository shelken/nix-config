{ secretVars, ... }:
{
  virtualisation.oci-containers.containers.derp = {
    image = "ghcr.io/shelken/derper:1.106.6@sha256:699bfe701f92c4b2439c3849c65a696eb8e867c0bcdba62464e079c349abb7ec";
    autoStart = true;
    environment = {
      TZ = "Asia/Shanghai";
      DERP_DOMAIN = "derp.${secretVars.mainDomain}";
      DERP_ADDR = ":8666";
      DERP_STUN_PORT = "3478";
      DERP_VERIFY_CLIENTS = "false";
    };
    volumes = [ "/var/run/tailscale/tailscaled.sock:/var/run/tailscale/tailscaled.sock" ];
    extraOptions = [ "--network=host" ];
    labels = {
      "homepage.group" = "VPS";
      "homepage.name" = "derp服务";
      "homepage.icon" = "tailscale.svg";
      "homepage.description" = "derp服务";
    };
  };
}
