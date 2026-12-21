#!/bin/sh
set -u

previous_bird_pid=${1:-0}
max_attempts=${1:+15}
max_attempts=${max_attempts:-1}

check() {
    nft list table inet fw4 >/dev/null 2>&1 || { echo "firewall 规则未加载"; return 1; }
    /etc/init.d/dnsmasq running || { echo "dnsmasq 未运行"; return 1; }
    /etc/init.d/avahi-daemon running || { echo "Avahi 未运行"; return 1; }
    [ "$(ubus call network.interface.wan status 2>/dev/null | jsonfilter -e '@.up' 2>/dev/null)" = true ] || { echo "WAN 未就绪"; return 1; }
    nft -j list flowtable inet fw4 ft 2>/dev/null | jsonfilter -e '@.nftables[*].flowtable.dev[*]' 2>/dev/null | grep -q . || {
        echo "Flow Table 未绑定接口"
        return 1
    }
    forward_rules=$(nft list chain inet fw4 forward 2>/dev/null) || {
        echo "forward 链不可读"
        return 1
    }
    printf '%s\n' "$forward_rules" | grep -q 'flow add @ft' || {
        echo "Flow Table 规则未加载"
        return 1
    }
    if uci -q get firewall.device_limits >/dev/null; then
        printf '%s\n' "$forward_rules" | grep -q 'limit rate over' || {
            echo "限速规则未加载"
            return 1
        }
    elif printf '%s\n' "$forward_rules" | grep -q 'limit rate over'; then
        echo "存在残留限速规则"
        return 1
    fi
    bird_pid=$(pidof bird || true)
    [ -n "$bird_pid" ] || { echo "BIRD 未运行"; return 1; }
    case " $bird_pid " in
        *" $previous_bird_pid "*) echo "BIRD 未重启"; return 1 ;;
    esac
    case "$bird_pid" in
        *" "*) echo "BIRD 正在重启"; return 1 ;;
    esac
    birdc show status 2>/dev/null | grep -q 'Daemon is up and running' || { echo "BIRD 无响应"; return 1; }
}

attempt=1
while [ "$attempt" -le "$max_attempts" ]; do
    if failure=$(check 2>&1); then
        echo "健康检查通过：WAN、dnsmasq、BIRD、Avahi、firewall、Flow Table"
        exit 0
    fi
    [ "$attempt" -eq "$max_attempts" ] || sleep 1
    attempt=$((attempt + 1))
done

echo "健康检查失败：$failure" >&2
exit 1
