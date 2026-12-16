{ secretVars, ... }:
{
  virtualisation.oci-containers.containers.derp = {
    image = "ghcr.io/shelken/derper:1.106.6@sha256:7752de6aefcf9b60c47c73955a261ec273fd6d09091b0a8f5fcc0a28820d5afa";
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
