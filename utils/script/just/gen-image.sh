#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: gen-image [x86_64|aarch64] [--builder <build-host>] [--compress]" >&2
  exit 2
}

arch="x86_64"
if (($#)) && [[ $1 != --* ]]; then
  arch=$1
  shift
fi

case "$arch" in
  x86_64 | aarch64) ;;
  *) usage ;;
esac

builder=""
builder_set=0
compress=0
while (($#)); do
  case "$1" in
    --builder)
      (($# >= 2)) || usage
      builder=$2
      builder_set=1
      shift 2
      ;;
    --builder=*)
      builder=${1#--builder=}
      builder_set=1
      shift
      ;;
    --compress)
      compress=1
      shift
      ;;
    *)
      usage
      ;;
  esac
done

host_system="${arch}-linux"
if ((builder_set == 0)) && [[ $arch == "x86_64" ]]; then
  builder="homelab-1"
fi
[[ $builder == "local" ]] && builder=""

attr=".#packages.${host_system}.vm-image"
toplevel_attr="${attr}.passthru.config.system.build.toplevel"
out_dir="${XDG_DATA_HOME:-$HOME/.local/share}/nix-images"
mkdir -p "$out_dir"
dest="${out_dir}/nixos-efi-${arch}.qcow2"
part="${dest}.part"
ssh_target=""
remote_tmp=""

cleanup() {
  rm -f "$part"
  if [[ -n $remote_tmp && -n $ssh_target ]]; then
    ssh -- "$ssh_target" "rm -f '$remote_tmp'" 2>/dev/null || true
  fi
}
trap cleanup EXIT

file_path=$(nix eval --raw "${attr}.passthru.filePath")
toplevel_path=$(nix eval --raw "${toplevel_attr}.outPath")
self_host=$(hostname -s)

if [[ -n $builder && ${builder#*@} != "$self_host" ]]; then
  if [[ $builder == *@* ]]; then
    ssh_target=$builder
  else
    ssh_target="root@${builder}"
  fi

  echo "gen-image: 在 ${ssh_target} 上构建 vm-image (${host_system})"
  store_out=$(nix build --eval-store auto --store "ssh-ng://${ssh_target}" \
    --no-link --print-out-paths "$attr")
  remote_img="${store_out}/${file_path}"

  builder_system=$(ssh -- "$ssh_target" 'nix --extra-experimental-features nix-command config show system')
  qemu_utils=$(nix build --eval-store auto --store "ssh-ng://${ssh_target}" \
    --no-link --print-out-paths --inputs-from . \
    "nixpkgs#legacyPackages.${builder_system}.qemu-utils")
  qemu_img="${qemu_utils}/bin/qemu-img"

  echo "gen-image: 闭包与镜像体积："
  ssh -- "$ssh_target" "
    set -euo pipefail
    nix path-info -Sh '$toplevel_path' 2>/dev/null || true
    ls -lh '$remote_img'
    '$qemu_img' info '$remote_img' | grep -E '^(file format|virtual size|disk size):' || true
  "

  if ((compress)); then
    remote_tmp="/tmp/gen-image-${arch}-$$.qcow2"
    echo "gen-image: 在 ${ssh_target} 压缩 qcow2..."
    ssh -- "$ssh_target" "'$qemu_img' convert -c -O qcow2 '$remote_img' '$remote_tmp' && ls -lh '$remote_tmp'"
    scp -- "${ssh_target}:${remote_tmp}" "$part"
  else
    scp -- "${ssh_target}:${remote_img}" "$part"
  fi
else
  echo "gen-image: 本地构建 vm-image (${host_system})"
  store_out=$(nix build --no-link --print-out-paths "$attr")
  local_img="${store_out}/${file_path}"

  local_system=$(nix --extra-experimental-features nix-command config show system)
  qemu_utils=$(nix build --no-link --print-out-paths --inputs-from . \
    "nixpkgs#legacyPackages.${local_system}.qemu-utils")
  qemu_img="${qemu_utils}/bin/qemu-img"

  echo "gen-image: 闭包与镜像体积："
  nix path-info -Sh "$toplevel_path" 2>/dev/null || true
  ls -lh "$local_img"
  "$qemu_img" info "$local_img" | grep -E '^(file format|virtual size|disk size):' || true

  if ((compress)); then
    "$qemu_img" convert -c -O qcow2 "$local_img" "$part"
  else
    install -m 644 "$local_img" "$part"
  fi
fi

mv -f "$part" "$dest"
ls -lh "$dest"
if command -v sha256sum >/dev/null 2>&1; then
  sha256sum "$dest"
else
  shasum -a 256 "$dest"
fi
