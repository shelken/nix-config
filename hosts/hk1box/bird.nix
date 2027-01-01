{
  lib,
  myvars,
  pkgs,
  ...
}:
let
  net = myvars.networking;
  ts = net.remoteTailscale;
  isTs = net.remoteTransport == "ts";
  hk1boxLan = net.hostAddress.hk1box.address;
  routerLan = net.hostAddress.router-mine.address;
  homePodRoutes = lib.concatMapStringsSep "\n" (line: "    ${line}") (
    lib.mapAttrsToList (
      host: cidr: "route ${cidr} via ${net.hostAddress.${host}.address};"
    ) net.homePodCidrs
  );
in
{
  services.bird = {
    enable = true;
    package = pkgs.bird2;
    checkConfig = true;
    config = ''
      router id ${hk1boxLan};
      log syslog { info, warning, error };

      define HK1BOX_ASN = ${toString ts.routerAsn};
      define ROUTER_ASN = 64513;
      define K8S_ASN = ${toString ts.k8sAsn};

      protocol device {
          scan time 10;
      }

      protocol direct {
          ipv4;
          interface "eth0", "tailscale0";
      }

      protocol static {
          ipv4;
          route ${ts.remoteIP}/32 via "tailscale0";
      ${homePodRoutes}
      }

      protocol kernel {
          ipv4 {
              import none;
              export filter {
                  if net ~ [ ${net.cidrs.k8sPod}{24,32} ] then accept;
                  reject;
              };
          };
          persist;
      }
      ${lib.optionalString isTs ''

        protocol bgp vps_oc_arm_ts {
            local as HK1BOX_ASN;
            neighbor ${ts.remoteIP} as K8S_ASN;
            multihop 10;
            hold time 30;
            keepalive time 10;
            connect retry time 15;

            ipv4 {
                import filter {
                    if net ~ [ ${net.cidrs.k8sPod}{24,32} ] then accept;
                    reject;
                };
                export none;
            };
        }
      ''}
      protocol bgp router_mine {
          local as HK1BOX_ASN;
          neighbor ${routerLan} as ROUTER_ASN;
          hold time 30;
          keepalive time 10;
          connect retry time 15;

          ipv4 {
              import none;
              export filter {
                  if proto = "vps_oc_arm_ts" || net = ${ts.remoteIP}/32 then accept;
                  reject;
              };
              next hop self;
          };
      }
    '';
  };
}
