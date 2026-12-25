{
  mylib,
  myvars,
  self,
  ...
}:
{
  imports = [
    self.modules.nixos.k8s
    self.modules.nixos.comin
    self.modules.nixos.lima-guest
  ];

  sops.defaultSopsFile = mylib.mkSopsFile "hosts/sakamoto-k8s.yaml";

  networking.hostName = "sakamoto-k8s";

  shelken.comin = {
    buildDelay = 3600;
    exporterListenAddress = myvars.networking.hostAddress.sakamoto-k8s.address;
  };

  shelken.disko.device = "/dev/vda";

  shelken.lima = {
    hostKey = myvars.limaUserKeys.sakamoto;
    sshPort = 60122;
    cpus = 8;
    # 宿主仅 16GiB，再多会与宿主上的其他进程叠加触发 macOS 内存压缩，拖垮 etcd 延迟导致控制器集体重启
    memory = "10G";
    disk = "80G";
    additionalDisks = [ "longhorn" ];
  };

  shelken.k3s = {
    role = "server";
    imageGC = {
      low = 45;
      high = 55;
    };
    dataMounts = [ "/mnt/lima-longhorn" ];
    # Longhorn 只在带此标签的节点建默认盘（createDefaultDiskLabeledNodes）
    nodeLabels = [ "node.longhorn.io/create-default-disk=true" ];
  };

  services.k3s.nodeTaint = [
    "node-role.kubernetes.io/control-plane=true:PreferNoSchedule"
  ];

  # Lima 附加盘 longhorn：Longhorn 的 defaultDataPath。按 label 挂，换盘或重建实例后 label 不变
  fileSystems."/mnt/lima-longhorn" = {
    label = "lima-longhorn";
    fsType = "ext4";
    # 盘缺席时照常开机，只拦住 k3s；否则进 emergency 模式，SSH 不可用
    options = [
      "nofail"
      "x-systemd.device-timeout=30s"
    ];
  };

  system.stateVersion = "26.05";
}
