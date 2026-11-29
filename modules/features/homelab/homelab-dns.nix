{ config, ... }:
{
  flake.modules.darwin.homelab.imports = [ config.flake.modules.darwin.homelab-dns ];

  flake.modules.darwin.homelab-dns =
    { myvars, ... }:
    {
      networking = {
        knownNetworkServices = [ "Ethernet" ];
        dns = [ myvars.networking.hostAddress.hk1box.address ];
        search = [ "lan" ];
      };
    };
}
