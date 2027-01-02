fw_die() {
  echo "${FW_NAME:-firmware}: $*" >&2
  exit 1
}

fw_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

fw_prepare_request() {
  local mode=$1 firmware=$2 uci=$3 lock=$4
  [[ $mode == update || $mode == build ]] || fw_die "未知模式 $mode"
  FW_REQUEST=$(jq -n --slurpfile f "$firmware" --slurpfile u "$uci" '
    $f[0] | del(.server) + {
      packages: ($f[0].packages + $u[0].packages | unique),
      client: "nix-config"
    }')
  if [[ $mode == build ]]; then
    [[ -f $lock ]] || fw_die "没有锁文件，先 update"
    [[ $(jq -S .request "$lock") == "$(jq -S . <<<"$FW_REQUEST")" ]] ||
      fw_die "声明与锁文件的请求不一致，先 update 并审查锁文件的 diff"
  fi
}

fw_verify_build_result() {
  local lock=$1 result=$2 mismatch=$3
  local drift name sha
  drift=$(jq -rn --slurpfile l "$lock" --argjson r "$result" '
    ($l[0].manifest) as $a | ($r.manifest) as $b
    | ($a + $b | keys[]) as $k | select($a[$k] != $b[$k])
    | "\($k): \($a[$k] // "-") -> \($b[$k] // "-")"')
  [[ -z $drift ]] || fw_die "构建出的包版本与锁文件不一致，软件源已更新；要接受就 update：
$drift"
  name=$(jq -r '.image.name' <<<"$result")
  sha=$(jq -r '.image.sha256' <<<"$result")
  [[ $(jq -r '.image.name' "$lock") == "$name" && $(jq -r '.image.sha256' "$lock") == "$sha" ]] ||
    fw_die "$mismatch"
}

fw_write_lock() {
  local lock=$1 result=$2
  jq . <<<"$result" >"$lock.tmp"
  mv -f "$lock.tmp" "$lock"
}

fw_prune_images() {
  local prefix=$1 dir=$2 lock=$3 keep=${4:-3}
  local current old f had_nullglob=0 index=0 sorted_file
  local images
  current=$(jq -r .image.name "$lock")
  if shopt -q nullglob; then had_nullglob=1; fi
  shopt -s nullglob
  images=()
  for f in "$dir"/*-sysupgrade.bin; do
    if [[ -f $f && ! -L $f ]]; then images+=("$f"); fi
  done
  if (( had_nullglob == 0 )); then shopt -u nullglob; fi
  if ((${#images[@]} <= keep)); then
    return 0
  fi
  sorted_file=$(mktemp) || return 1
  if ! python3 -c '
import os, sys
paths = sys.argv[1:]
paths.sort(key=os.path.getmtime, reverse=True)
sys.stdout.buffer.write(b"".join(os.fsencode(p) + b"\0" for p in paths))
' "${images[@]}" >"$sorted_file"; then
    rm -f -- "$sorted_file"
    return 1
  fi
  while IFS= read -r -d '' old; do
    if (( index >= keep )) && [[ $(basename "$old") != "$current" ]]; then
      rm -f -- "$old"
      echo "$prefix: 清理 $(basename "$old")"
    fi
    index=$((index + 1))
  done < "$sorted_file"
  rm -f -- "$sorted_file"
}
