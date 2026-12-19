info=$(/usr/sbin/diskutil info -plist "$volume")
field() {
  /usr/bin/plutil -extract "$1" raw - <<< "$info"
}

[[ "$(field MountPoint)" == "$volume" ]]
identity=/private/var/db/github-runner-volume
[[ -s "$identity" && "$(field VolumeUUID)" == "$(<"$identity")" ]]
[[ "$(field GlobalPermissionsEnabled)" == true ]]
[[ -d "$root" && ! -L "$root" && -w "$root" ]]
