info=$(/usr/sbin/diskutil info -plist "$volume")
field() {
  /usr/bin/plutil -extract "$1" raw - <<< "$info"
}

[[ "$(field MountPoint)" == "$volume" ]]
[[ "$(field VolumeUUID)" == "$(< /private/var/db/github-runner-volume)" ]]
[[ "$(field GlobalPermissionsEnabled)" == true ]]
[[ -d "$root" && ! -L "$root" && -w "$root" ]]
