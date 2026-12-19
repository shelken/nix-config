field() {
  /usr/bin/plutil -extract "$2" raw - <<< "$1"
}

info=$(/usr/sbin/diskutil info -plist "$volume")
uuid=$(field "$info" VolumeUUID)
[[ -n "$uuid" && "$(field "$info" MountPoint)" == "$volume" ]]
if [[ "$(field "$info" TotalSize)" != "$((150 * 1024 ** 3))" ]]; then
  echo "CI 卷配额不符，拒绝启动" >&2
  exit 1
fi
