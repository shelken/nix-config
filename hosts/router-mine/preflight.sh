#!/bin/sh
. /lib/functions.sh

check_sta() {
    local mode disabled
    config_get mode "$1" mode
    config_get_bool disabled "$1" disabled 0
    if [ "$mode" = sta ] && [ "$disabled" = 0 ]; then
        echo "热点中继（$1）已启用，先在 LuCI 关掉再下发" >&2
        exit 1
    fi
}

if [ -f /etc/config/wireless ]; then
    config_load wireless || exit 1
    config_foreach check_sta wifi-iface
fi

pidof bird || echo 0
