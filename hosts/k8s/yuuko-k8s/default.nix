{ myvars, self, ... }:
{
  imports = [
    self.modules.nixos.k8s
    self.modules.nixos.lima-guest
    self.modules.nixos.nix-niks3-upload
  ];

  shelken.disko = {
    device = "/dev/vda";
    layout = "btrfs";
  };
  shelken.impermanence.enable = true;

  shelken.lima = {
    hostKey = myvars.limaUserKeys.yuuko;
    sshPort = 60123;
    cpus = 6;
    memory = "12G";
    disk = "60G";
  };

  shelken.k3s = {
    systemReserved = "cpu=500m,memory=3072Mi";
    nodeLabels = [ "node-type=lightweight" ];
  };

  system.stateVersion = "26.05";
}
