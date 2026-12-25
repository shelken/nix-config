#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: anywhere-kexec <主机> <目标地址> [--remote-download]" >&2
  exit 2
}

(($# >= 2)) || usage
host=$1
target=$2
shift 2

remote_download=0
while (($#)); do
  case "$1" in
    --remote-download)
      remote_download=1
      shift
      ;;
    *)
      usage
      ;;
  esac
done

command -v nixos-anywhere >/dev/null || {
  echo "PATH 里没有 nixos-anywhere：先 nix develop" >&2
  exit 1
}

[[ $target == *@* ]] || target="root@${target}"
arch=$(nix eval --raw ".#nixosConfigurations.${host}.pkgs.stdenv.hostPlatform.parsed.cpu.name")
release="${KEXEC_RELEASE:-}"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
kexec_args=()
((remote_download)) && kexec_args+=(--url)
kexec_src=$("${script_dir}/kexec-cache.sh" "${kexec_args[@]}" "$arch" "$release")

exec nixos-anywhere -f ".#${host}" --target-host "$target" --phases kexec --kexec-extra-flags '-c' --kexec "$kexec_src"
