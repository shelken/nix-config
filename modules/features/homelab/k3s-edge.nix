{ ... }:
{
  flake.modules.nixos.k3s-edge =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.k3sEdge;
      yaml = pkgs.formats.yaml { };
      # renovate: datasource=github-releases depName=k3s-io/k3s
      k3sMinor = "1.37";

      k3sConfig = {
        cluster-cidr = cfg.clusterCidr;
        service-cidr = cfg.serviceCidr;
        disable = [
          "traefik"
          "gateway-api-crd"
        ];
        disable-cloud-controller = true;
        docker = false;
        embedded-registry = false;
        kubelet-arg = [
          "image-gc-low-threshold=75"
          "image-gc-high-threshold=80"
          "feature-gates=ImageVolume=true"
          "system-reserved=memory=1024Mi"
          "eviction-hard=memory.available<500Mi,nodefs.available<5%,imagefs.available<5%"
        ];
        kube-apiserver-arg = [
          "--feature-gates=ImageVolume=true,MutatingAdmissionPolicy=true,ResourceHealthStatus=true"
          "--runtime-config=admissionregistration.k8s.io/v1beta1=true"
        ];
        secrets-encryption = true;
        tls-san = [ config.networking.hostName ] ++ cfg.tlsSan;
        write-kubeconfig-mode = "0600";
      };
    in
    {
      options.shelken.k3sEdge = {
        clusterCidr = lib.mkOption {
          type = lib.types.str;
          default = "10.44.0.0/16";
          description = "Pod 网段，需与主集群网段隔离";
        };
        serviceCidr = lib.mkOption {
          type = lib.types.str;
          default = "10.45.0.0/16";
          description = "Service 网段，需与主集群网段隔离";
        };
        tlsSan = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "额外写入 kube-apiserver 证书的 SAN";
        };
      };

      config = {
        assertions = [
          {
            assertion = !config.zramSwap.enable && config.swapDevices == [ ];
            message = "k3s-edge: kubelet 默认拒绝在开启 swap 时启动，不得启用 zramSwap 或 swapDevices";
          }
        ];

        zramSwap.enable = lib.mkForce false;

        boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkDefault 1;

        networking.firewall = {
          checkReversePath = lib.mkDefault "loose";
          trustedInterfaces = [
            "cni0"
            "flannel.1"
          ];
          allowedTCPPorts = [
            80
            443
          ];
          allowedUDPPorts = [ 443 ];
        };

        services.k3s = {
          enable = true;
          role = "server";
          package = pkgs."k3s_${lib.replaceStrings [ "." ] [ "_" ] k3sMinor}";
          configPath = yaml.generate "k3s-edge-config.yaml" k3sConfig;
        };

        systemd.services.k3s = lib.mkIf config.services.tailscale.enable {
          after = [ "tailscaled.service" ];
          wants = [ "tailscaled.service" ];
        };
      };
    };
}
