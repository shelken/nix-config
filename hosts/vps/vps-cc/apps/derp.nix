{ secretVars, ... }:
{
  virtualisation.oci-containers.containers.derp = {
    image = "ghcr.io/shelken/derper:1.106.6@sha256:0dfb755379e890e8f79d7555ac69b9950788ee0969f73b4a97cc4e72b862f4d4";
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
