dataInfo=$(/usr/sbin/diskutil info -plist "$data")
container=$(field "$dataInfo" APFSContainerReference)
[[ "$(field "$dataInfo" MountPoint)" == "$data" ]]
[[ -n "$container" && "$(field "$info" APFSContainerReference)" == "$container" ]]
if [[ -f "$identity" && "$(<"$identity")" != "$uuid" ]]; then
  echo "CI 卷已更换，拒绝修改所有权" >&2
  exit 1
fi

if [[ "$(field "$info" GlobalPermissionsEnabled)" != true ]]; then
  /usr/sbin/diskutil enableOwnership "$volume"
  info=$(/usr/sbin/diskutil info -plist "$volume")
  [[ "$(field "$info" GlobalPermissionsEnabled)" == true ]]
fi
/usr/sbin/chown root:wheel "$volume"
/bin/chmod 755 "$volume"
[[ ! -L "$root" ]]
/usr/bin/install -d -m 700 -o "$user" -g "$user" "$root"
printf '%s\n' "$uuid" > "$identity"
/bin/chmod 644 "$identity"
if ! /usr/bin/mdutil -i off "$volume"; then
  echo "CI 卷未能关闭 Spotlight 索引" >&2
fi
