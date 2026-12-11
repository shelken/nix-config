{ secretVars, ... }:
{
  virtualisation.oci-containers.containers.derp = {
    image = "fredliang/derper:v1.106.4@sha256:6126024833c1c9dfa11b063120c6487e2ca9766fe759bd301af635f87a9337b6";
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
