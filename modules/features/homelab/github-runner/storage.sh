gib=$((1024 * 1024))
cache="$root/cache"
[[ ! -L "$cache" ]]
mkdir -p "$cache"

usage() {
  /bin/df -kP "$1" | /usr/bin/awk -v column="$2" 'NR == 2 { print $column }'
}

weekly=false
if [[ ! -f "$cache/.checked" || -n "$(find "$cache/.checked" -mtime +6 -print)" ]]; then
  weekly=true
fi

cacheUsage=""
used=$(usage "$volume" 3)
if (( used >= 80 * gib )); then
  cacheUsage=$(du -kxd 1 "$cache")
  cacheKiB=$(tail -n 1 <<< "$cacheUsage" | cut -f1)
  if (( cacheKiB >= 80 * gib )); then
    echo "回收超过 80 GiB 的构建缓存"
    rm -rf "$cache"
    mkdir "$cache"
    weekly=true
  fi
elif "$weekly"; then
  cacheUsage=$(du -kxd 1 "$cache") || cacheUsage=""
fi

if "$weekly"; then
  for dir in "$cache"/*; do
    [[ -d "$dir" && ! -L "$dir" ]] || continue
    recent=$(find "$dir" -type f -mtime -14 -print -quit)
    if [[ -z "$recent" ]]; then
      rm -rf "$dir"
    fi
  done
  touch "$cache/.checked"
fi

internal=$(usage /System/Volumes/Data 4)
external=$(/usr/sbin/diskutil info -plist "$volume" | /usr/bin/plutil -extract APFSContainerFree raw -)
available=$(usage "$volume" 4)
if (( internal < 35 * gib || external < 200 * gib * 1024 || available < 30 * gib )); then
  printf '磁盘余量不足（可用/最低 GiB）：内置 %d/35，外置 %d/200，CI 卷 %d/30\n' \
    "$((internal / gib))" "$((external / gib / 1024))" "$((available / gib))" >&2
  exit 1
fi

link_cache() {
  local path="$1" target="$cache/$2"
  if [[ -L "$target" ]]; then
    echo "拒绝使用指向其他位置的缓存目录：$target" >&2
    exit 1
  fi
  mkdir -p "$target" "${path%/*}"
  if [[ -L "$path" && "$(readlink "$path")" == "$target" ]]; then
    return
  fi
  if [[ -e "$path" || -L "$path" ]]; then
    echo "缓存路径已被占用，保留原有内容：$path" >&2
    exit 1
  fi
  ln -s "$target" "$path"
}
