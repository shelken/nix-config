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
  local current old
  local images
  current=$(jq -r .image.name "$lock")
  shopt -s nullglob
  images=("$dir"/*-sysupgrade.bin)
  if ((${#images[@]} > keep)); then
    while IFS= read -r old; do
      if [[ $(basename "$old") != "$current" ]]; then
        rm -f "$old"
        echo "$prefix: 清理 $(basename "$old")"
      fi
    done < <(ls -t "${images[@]}" | tail -n +$((keep + 1)))
  fi
}
