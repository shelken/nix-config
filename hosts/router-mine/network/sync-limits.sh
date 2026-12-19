set -eu

path=/etc/device-limits.sh
expected=
case "$1" in
    true)
        [ "$(uci get firewall.device_limits.path)" = "$path" ]
        digest=$(md5sum "$path")
        expected="device-limits:${digest%% *}"
        ;;
    false)
        sections=$(uci show firewall)
        case "$sections" in *"firewall.device_limits="*) exit 1 ;; esac
        rm -f "$path"
        ;;
    *) exit 1 ;;
esac

active_marker() {
    forward=$(nft list chain inet fw4 forward) || exit 1
    printf '%s\n' "$forward" | sed -n 's/.*comment "\(device-limits:[a-f0-9]*\)".*/\1/p'
}

active=$(active_marker)
[ "$active" != "$expected" ] || exit 0
fw4 check
fw4 reload
active=$(active_marker)
[ "$active" = "$expected" ] || { echo "Device limits not applied" >&2; exit 1; }
