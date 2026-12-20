#!/bin/sh
set -u

previous_bird_pid=${1:-0}

check() {
    nft list table inet fw4 >/dev/null 2>&1 || { echo "firewall 规则未加载"; return 1; }
    /etc/init.d/dnsmasq running || { echo "dnsmasq 未运行"; return 1; }
    /etc/init.d/avahi-daemon running || { echo "Avahi 未运行"; return 1; }
    [ "$(ubus call network.interface.wan status | jsonfilter -e '@.up')" = true ] || { echo "WAN 未就绪"; return 1; }
    nft -j list flowtable inet fw4 ft | jsonfilter -e '@.nftables[*].flowtable.dev' | grep -q . || {
        echo "Flow Table 未绑定接口"
        return 1
    }
    if uci -q get firewall.device_limits >/dev/null; then
        nft list chain inet fw4 forward | grep -q 'limit rate over' || {
            echo "限速规则未加载"
            return 1
        }
    fi
    bird_pid=$(pidof bird)
    [ -n "$bird_pid" ] || { echo "BIRD 未运行"; return 1; }
    [ "$bird_pid" != "$previous_bird_pid" ] || { echo "BIRD 未重启"; return 1; }
    birdc show status | grep -q 'Daemon is up and running' || { echo "BIRD 无响应"; return 1; }
}

attempt=1
while [ "$attempt" -le 15 ]; do
    if failure=$(check 2>&1); then
        echo "健康检查通过：WAN、dnsmasq、BIRD、Avahi、Flow Table"
        exit 0
    fi
    [ "$attempt" -eq 15 ] || sleep 1
    attempt=$((attempt + 1))
done

echo "健康检查失败：$failure" >&2
exit 1
