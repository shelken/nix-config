if [[ ! -d "$volume" ]]; then
  echo "CI 卷未挂载，跳过初始化" >&2
  exit 0
fi

info() {
  /usr/sbin/diskutil info -plist "$1" | /usr/bin/plutil -extract "$2" raw -
}

[[ "$(info "$volume" MountPoint)" == "$volume" ]]
[[ "$(info "$data" MountPoint)" == "$data" ]]
container=$(info "$data" APFSContainerReference)
[[ -n "$container" && "$(info "$volume" APFSContainerReference)" == "$container" ]]
[[ "$(info "$volume" TotalSize)" == "$((150 * 1024 ** 3))" ]]

identity=/private/var/db/github-runner-volume
uuid=$(info "$volume" VolumeUUID)
if [[ -f "$identity" && "$(<"$identity")" != "$uuid" ]]; then
  echo "CI 卷已更换，拒绝修改所有权" >&2
  exit 1
fi

if [[ "$(info "$volume" GlobalPermissionsEnabled)" != true ]]; then
  /usr/sbin/diskutil enableOwnership "$volume"
fi
[[ "$(info "$volume" GlobalPermissionsEnabled)" == true ]]
/usr/sbin/chown root:wheel "$volume"
/bin/chmod 755 "$volume"
[[ ! -L "$volume/runner" ]]
/usr/bin/install -d -m 700 -o "$user" -g "$user" "$volume/runner"
printf '%s\n' "$uuid" > "$identity"
/bin/chmod 644 "$identity"
if ! /usr/bin/mdutil -i off "$volume"; then
  echo "CI 卷未能关闭 Spotlight 索引" >&2
fi
