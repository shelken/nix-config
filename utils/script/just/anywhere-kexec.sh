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

[[ $target == *@* ]] || target="root@${target}"

if [[ $(nix eval --json ".#nixosConfigurations.${host}.config.system.build" --apply 'b: b ? kexecBoot') == "true" ]]; then
  if ((remote_download)); then
    echo "anywhere-kexec: ${host} 使用 system.build.kexecBoot（已在目标机构建，忽略 --remote-download）" >&2
  fi
  kexec_boot=$(nix build --no-link --print-out-paths \
    --eval-store auto --store "ssh-ng://${target}" \
    ".#nixosConfigurations.${host}.config.system.build.kexecBoot")
  echo "anywhere-kexec: 触发 ${target} 执行 ${kexec_boot}..." >&2
  ssh "$target" bash -s -- "$kexec_boot" <<'EOF'
set -euo pipefail
if [ "$(id -u)" -ne 0 ]; then
  exec sudo "$1"
fi
exec "$1"
EOF
  exit 0
fi

command -v nixos-anywhere >/dev/null || {
  echo "PATH 里没有 nixos-anywhere：先 nix develop" >&2
  exit 1
}

arch=$(nix eval --raw ".#nixosConfigurations.${host}.pkgs.stdenv.hostPlatform.parsed.cpu.name")
release="${KEXEC_RELEASE:-}"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
kexec_args=()
((remote_download)) && kexec_args+=(--url)
kexec_src=$("${script_dir}/kexec-cache.sh" "${kexec_args[@]}" "$arch" "$release")

exec nixos-anywhere -f ".#${host}" --target-host "$target" --phases kexec --kexec-extra-flags '-c' --kexec "$kexec_src"
