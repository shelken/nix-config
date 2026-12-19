gib=$((1024 * 1024))
cache="$root/cache"
[[ ! -L "$cache" ]]
mkdir -p "$cache"

usage() {
  /bin/df -kP "$1" | /usr/bin/awk -v column="$2" 'NR == 2 { print $column }'
}

used=$(usage "$volume" 3)
if (( used >= 80 * gib )); then
  cacheKiB=$(du -sk "$cache" | cut -f1)
  if (( cacheKiB >= 80 * gib )); then
    echo "回收超过 80 GiB 的构建缓存"
    rm -rf "$cache"
    mkdir "$cache"
  fi
fi

if [[ ! -f "$cache/.checked" || -n "$(find "$cache/.checked" -mtime +6 -print)" ]]; then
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
external=$(field APFSContainerFree)
available=$(usage "$volume" 4)
if (( internal < 35 * gib || external < 200 * gib * 1024 || available < 30 * gib )); then
  printf '磁盘余量不足（可用/最低 GiB）：内置 %d/35，外置 %d/200，CI 卷 %d/30\n' \
    "$((internal / gib))" "$((external / gib / 1024))" "$((available / gib))" >&2
  exit 1
fi
