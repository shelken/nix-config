{ myvars, ... }:
let
  net = myvars.networking;
  ip = name: net.hostAddress.${name}.address;
in
{
  uci.packages = [ "bird2c" ];
  uci.restartServices = [ "bird" ];

  uci.files = [
    {
      path = "/etc/bird.conf";
      content = ''
        router id ${ip "router-mine"};
        log syslog { info, warning, error };

        define LOCAL_ASN = 64513;
        define K8S_ASN = ${toString net.remoteTailscale.k8sAsn};
        define HK1BOX_ASN = ${toString net.remoteTailscale.routerAsn};

        protocol device {
            scan time 10;
        }

        protocol direct {
            ipv4;
            interface "br-lan", "br-lan.*", "wg_remote";
        }

        protocol kernel {
            ipv4 {
                import all;
                export all;
            };
            merge paths on;
            persist;
            learn;
        }

        template bgp k8s {
            local as LOCAL_ASN;
            hold time 9;
            keepalive time 3;
            connect retry time 10;

            ipv4 {
                import filter {
                    if net ~ [ ${net.cidrs.k8sLb}{24,32}, ${net.cidrs.k8sPod}{16,32} ] then accept;
                    reject;
                };
                export none;
                next hop self;
            };
        }

        protocol bgp sakamoto_k8s from k8s {
            neighbor ${ip "sakamoto-k8s"} as K8S_ASN;
        }
        protocol bgp homelab_1 from k8s {
            neighbor ${ip "homelab-1"} as K8S_ASN;
        }
        protocol bgp yuuko_k8s from k8s {
            neighbor ${ip "yuuko-k8s"} as K8S_ASN;
        }

        # 远程节点经 WireGuard 对等，仅接受其 PodCIDR，拒绝任何家庭 LB VIP 通告
        protocol bgp vps_oc_arm {
            local as LOCAL_ASN;
            neighbor ${net.remoteWireguard.remoteIP} as K8S_ASN;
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
                next hop self;
            };
        }

        # TS 模式下经 hk1box 中继对等，仅接受远程 PodCIDR 与远程节点 TS 地址
        protocol bgp hk1box {
            local as LOCAL_ASN;
            neighbor ${ip "hk1box"} as HK1BOX_ASN;
            hold time 30;
            keepalive time 10;
            connect retry time 15;

            ipv4 {
                import filter {
                    if net ~ [ ${net.cidrs.k8sPod}{24,32}, ${net.remoteTailscale.remoteIP}/32 ] then accept;
                    reject;
                };
                export none;
                next hop self;
            };
        }
      '';
    }
  ];
}
