{ myvars, self, ... }:
{
  imports = [
    self.modules.nixos.k8s
    self.modules.nixos.lima-guest
    self.modules.nixos.comin
    self.modules.nixos.nix-niks3-upload
  ];

  networking.hostName = "yuuko-k8s";

  shelken.comin.exporterListenAddress = myvars.networking.hostAddress.yuuko-k8s.address;

  shelken.disko.device = "/dev/vda";

  shelken.lima = {
    hostKey = myvars.limaUserKeys.yuuko;
    sshPort = 60123;
    cpus = 6;
    memory = "12G";
    disk = "40G";
  };

  shelken.k3s = {
    role = "agent";
    nodeLabels = [ "node-type=lightweight" ];
  };

  system.stateVersion = "26.05";
}
