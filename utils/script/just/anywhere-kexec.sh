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

has_custom_kexec=$(nix eval --json ".#nixosConfigurations.${host}.config.system.build" --apply 'b: b ? kexecTarball')
if [[ "$has_custom_kexec" == "true" ]]; then
  if ((remote_download)); then
    echo "anywhere-kexec: ${host} 使用主机声明的 system.build.kexecTarball（已在目标机构建，忽略 --remote-download）" >&2
  fi
  kexec_drv=$(nix eval --raw ".#nixosConfigurations.${host}.config.system.build.kexecTarball.drvPath")
  echo "anywhere-kexec: 向 ${target} 推送派生并构建定制 kexec 镜像..." >&2
  nix copy --derivation --no-check-sigs --to "ssh://${target}" "$kexec_drv"
  tarball=$(ssh "$target" bash -s -- "$kexec_drv" <<'EOF'
set -euo pipefail
nix --extra-experimental-features 'nix-command flakes' build --no-link --print-out-paths "${1}^*" | head -n1
EOF
  )
  [[ -n "$tarball" ]] || {
    echo "anywhere-kexec: 目标机未返回 kexecTarball 输出路径" >&2
    exit 1
  }
  echo "anywhere-kexec: 触发 ${target} 执行 ${tarball}..." >&2
  out=$(ssh "$target" bash -s -- "$tarball" <<'EOF' 2>&1 || true
set -euo pipefail
tmp=$(mktemp -d)
tar -xf "$1" -C "$tmp"
setsid --wait "$tmp/kexec/run" --kexec-extra-flags '-c' 2>&1 | tee "$tmp/nixos-anywhere.log"
EOF
  )
  printf '%s\n' "$out"
  if ! grep -q 'machine will boot into nixos' <<<"$out"; then
    echo "anywhere-kexec: kexec 未确认进入启动阶段，请检查上方日志" >&2
    exit 1
  fi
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
