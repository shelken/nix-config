#!/bin/sh
set -u

check() {
    nft list table inet fw4 >/dev/null 2>&1 || { echo "firewall 未就绪"; return 1; }
    /etc/init.d/dnsmasq running || { echo "dnsmasq 未运行"; return 1; }
    /etc/init.d/avahi-daemon running || { echo "Avahi 未运行"; return 1; }
    [ "$(ubus call network.interface.wan status 2>/dev/null | jsonfilter -e '@.up' 2>/dev/null)" = true ] || { echo "WAN 未就绪"; return 1; }
    birdc show status 2>/dev/null | grep -q 'Daemon is up and running' || { echo "BIRD 未就绪"; return 1; }
}

attempt=1
while [ "$attempt" -le 10 ]; do
    if failure=$(check 2>&1); then
        echo "健康检查通过：WAN、dnsmasq、BIRD、Avahi、firewall"
        exit 0
    fi
    [ "$attempt" -eq 10 ] || sleep 1
    attempt=$((attempt + 1))
done

echo "健康检查失败：$failure" >&2
exit 1
