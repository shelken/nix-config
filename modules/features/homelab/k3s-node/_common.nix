{ lib }:
let
  # renovate: datasource=github-releases depName=k3s-io/k3s
  k3sMinor = "1.37";
in
{
  mkPackage = pkgs: pkgs."k3s_${lib.replaceStrings [ "." ] [ "_" ] k3sMinor}";

  mkKubeletArgs =
    {
      imageGCLow ? 75,
      imageGCHigh ? 80,
      extraArgs ? [ ],
    }:
    [
      "image-gc-low-threshold=${toString imageGCLow}"
      "image-gc-high-threshold=${toString imageGCHigh}"
      "feature-gates=ImageVolume=true"
    ]
    ++ extraArgs
    ++ [ "eviction-hard=memory.available<500Mi,nodefs.available<5%,imagefs.available<5%" ];

  mkCommonAssertions =
    {
      prefix,
      config,
      options,
      sopsMessage,
    }:
    [
      {
        assertion = !config.zramSwap.enable && config.swapDevices == [ ];
        message = "${prefix}: kubelet 默认拒绝在开启 swap 时启动，不得启用 zramSwap 或 swapDevices";
      }
      {
        assertion = options ? sops;
        message = "${prefix}: ${sopsMessage}";
      }
    ];

  defaultServerAddr = myvars: "https://${myvars.networking.hostAddress."sakamoto-k8s".address}:6443";

  mkAgentTokenSecret = mylib: {
    sopsFile = mylib.mkSopsFile "k8s.yaml";
  };

  persistDirectories = [
    "/etc/rancher/node"
    "/var/lib/rancher/k3s"
    "/var/lib/kubelet"
    "/var/lib/cni"
    "/opt/cni/bin"
    "/var/lib/fluent-bit"
    "/var/mnt/local-hostpath"
    "/data/envoy-geoip"
  ];
}
