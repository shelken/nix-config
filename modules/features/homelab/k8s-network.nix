{ config, ... }:
{
  flake.modules.nixos.k8s.imports = [ config.flake.modules.nixos.k8s-network ];

  flake.modules.nixos.k8s-network =
    {
      config,
      lib,
      inputs,
      myvars,
      ...
    }:
    let
      net = import (inputs.secrets + "/hosts/${config.networking.hostName}/network.nix");
    in
    {
      networking.useNetworkd = true;
      networking.useDHCP = false;
      services.resolved.enable = true;

      systemd.network = {
        links."10-eth1" = {
          matchConfig.PermanentMACAddress = net.lanMac;
          linkConfig.Name = "eth1";
        };
        netdevs = lib.genAttrs [ "eth1.50" ] (name: {
          netdevConfig = {
            Kind = "vlan";
            Name = name;
          };
          vlanConfig.Id = lib.toInt (lib.last (lib.splitString "." name));
        });
        networks = {
          "10-eth1" = {
            matchConfig.Name = "eth1";
            DHCP = "ipv4";
            vlan = [ "eth1.50" ];
            dns = [ myvars.networking.hostAddress.hk1box.address ];
            networkConfig = {
              DNSDefaultRoute = true;
              IPv6AcceptRA = true;
            };
            dhcpV4Config = {
              UseDNS = false;
              RouteMetric = 100;
              ClientIdentifier = "mac";
            };
            ipv6AcceptRAConfig = {
              UseDNS = false;
              UseDomains = false;
              UseGateway = false;
            };
            routes = [
              {
                Destination = myvars.networking.cidrs.remoteWg;
                Gateway = myvars.networking.hostAddress.router-mine.address;
              }
              {
                Destination = "${myvars.networking.remoteTailscale.remoteIP}/32";
                Gateway = myvars.networking.hostAddress.hk1box.address;
              }
              {
                Destination = myvars.networking.cidrs.k8sPod;
                Gateway =
                  if myvars.networking.remoteTransport == "ts" then
                    myvars.networking.hostAddress.hk1box.address
                  else
                    myvars.networking.hostAddress.router-mine.address;
              }
            ];
          };
          "30-vlan" = {
            matchConfig.Name = "eth1.*";
            networkConfig = {
              DHCP = "no";
              DNSDefaultRoute = false;
            };
            ipv6AcceptRAConfig = {
              UseDNS = false;
              UseDomains = false;
              UseGateway = false;
            };
            linkConfig.RequiredForOnline = "no";
          };
        };
      };
    };
}
