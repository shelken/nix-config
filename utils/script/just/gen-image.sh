#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法:
  just gen-image [x86_64|aarch64] [--builder <构建机>] [--compress] [--dry-run]
  just gen-image hk1box-usb --builder <构建机> [--dry-run]

目标:
  x86_64       UEFI VM 镜像（默认目标），默认在 homelab-1 构建
  aarch64      UEFI VM 镜像，默认在本机构建
  hk1box-usb   HK1 救援镜像（img.zst），必须指定 --builder

参数:
  --builder <构建机>   local、主机名或 用户@主机名
  --compress           压缩 qcow2，仅适用于 VM 镜像
  --dry-run            只在本机求值并显示计划，不构建、不传输
  -h, --help           显示用法

输出目录: ~/Downloads/"
}

main() {
  target="x86_64"
  if (($#)) && [[ $1 != -* ]]; then
    target=$1
    shift
  fi

  builder=""
  builder_set=0
  compress=0
  dry_run=0
  while (($#)); do
    case "$1" in
      --builder)
        if (($# < 2)) || [[ -z $2 || $2 == -* ]]; then
          usage >&2
          exit 2
        fi
        builder=$2
        builder_set=1
        shift 2
        ;;
      --builder=?*)
        builder=${1#--builder=}
        builder_set=1
        shift
        ;;
      --compress)
        compress=1
        shift
        ;;
      --dry-run)
        dry_run=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        usage >&2
        exit 2
        ;;
    esac
  done

  out_dir="$HOME/Downloads"
  build=(nix build --no-link --print-out-paths)
  case "$target" in
    hk1box-usb)
      if ((compress)); then
        echo "hk1box-usb 已使用 zstd 压缩，--compress 仅用于 qcow2" >&2
        exit 2
      fi
      if ((builder_set == 0)); then
        echo "请用 --builder hk1box 指定构建机，或用 --builder local 在本机构建" >&2
        exit 2
      fi
      attr=".#nixosConfigurations.hk1box.config.system.build.usbImage"
      file_path=$(nix eval --raw "${attr}.passthru.config.image.filePath")
      dest="${out_dir}/${file_path##*/}"
      build+=(--max-jobs 1 --cores 1)
      ;;
    x86_64 | aarch64)
      if ((builder_set == 0)) && [[ $target == "x86_64" ]]; then
        builder="homelab-1"
      fi
      attr=".#packages.${target}-linux.vm-image"
      file_path=$(nix eval --raw "${attr}.passthru.filePath")
      toplevel_path=$(nix eval --raw "${attr}.passthru.config.system.build.toplevel.outPath")
      dest="${out_dir}/nixos-efi-${target}.qcow2"
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac

  ssh_target=""
  if [[ -n $builder && $builder != local && ${builder#*@} != "$(hostname -s)" ]]; then
    ssh_target=$builder
    [[ $builder == *@* ]] || ssh_target="root@${builder}"
    build+=(--eval-store auto --store "ssh-ng://${ssh_target}")
  fi
  build+=("$attr")
  echo "gen-image: ${target}，构建机 ${ssh_target:-local}，${file_path} → ${dest}"
  if ((dry_run)); then
    printf '%q ' "${build[@]}"
    printf '\n'
    exit 0
  fi

  if [[ -n $ssh_target ]] && ! command -v rsync >/dev/null; then
    echo "gen-image: 从远端拉取镜像需要 rsync" >&2
    exit 1
  fi
  mkdir -p "$out_dir"
  stage=$(mktemp -d "$out_dir/.gen-image.XXXXXXXX")
  part="$stage/${dest##*/}"
  remote_tmp=""

  trap '
    rm -f "$part"
    rmdir "$stage"
    if [[ -n $remote_tmp ]]; then
      ssh -- "$ssh_target" rm -f "$remote_tmp" 2>/dev/null || true
    fi
  ' EXIT

  store_out=$("${build[@]}")
  img="${store_out}/${file_path}"
  if [[ $target != hk1box-usb && -n $ssh_target ]]; then
    builder_system=$(ssh -- "$ssh_target" 'nix --extra-experimental-features nix-command config show system')
    qemu_utils=$(nix build --eval-store auto --store "ssh-ng://${ssh_target}" \
      --no-link --print-out-paths --inputs-from . \
      "nixpkgs#legacyPackages.${builder_system}.qemu-utils")
    qemu_img="${qemu_utils}/bin/qemu-img"

    echo "gen-image: 闭包与镜像体积："
    ssh -- "$ssh_target" "
    set -euo pipefail
    nix path-info -Sh '$toplevel_path' 2>/dev/null || true
    ls -lh '$img'
    '$qemu_img' info '$img' | grep -E '^(file format|virtual size|disk size):' || true
  "

    if ((compress)); then
      remote_tmp="/tmp/gen-image-${target}-$$.qcow2"
      echo "gen-image: 在 ${ssh_target} 压缩 qcow2..."
      ssh -- "$ssh_target" "'$qemu_img' convert -c -O qcow2 '$img' '$remote_tmp' && ls -lh '$remote_tmp'"
      img=$remote_tmp
    fi
  elif [[ $target != hk1box-usb ]]; then
    local_system=$(nix --extra-experimental-features nix-command config show system)
    qemu_utils=$(nix build --no-link --print-out-paths --inputs-from . \
      "nixpkgs#legacyPackages.${local_system}.qemu-utils")
    qemu_img="${qemu_utils}/bin/qemu-img"

    echo "gen-image: 闭包与镜像体积："
    nix path-info -Sh "$toplevel_path" 2>/dev/null || true
    ls -lh "$img"
    "$qemu_img" info "$img" | grep -E '^(file format|virtual size|disk size):' || true
  fi

  if [[ -n $ssh_target ]]; then
    expected=$(ssh -- "$ssh_target" "sha256sum < '$img'")
    echo "gen-image: rsync 拉取 ${dest##*/}"
    rsync --info=progress2 --no-whole-file --ignore-times \
      --copy-dest="$out_dir" --partial-dir="$out_dir/.rsync-partial" \
      -- "${ssh_target}:${img}" "$part"
  elif ((compress)); then
    "$qemu_img" convert -c -O qcow2 "$img" "$part"
  else
    install -m 644 "$img" "$part"
  fi

  if command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum <"$part")
  else
    digest=$(shasum -a 256 <"$part")
  fi
  if [[ -n $ssh_target && ${digest%% *} != "${expected%% *}" ]]; then
    echo "gen-image: SHA-256 不一致，已取消保存" >&2
    exit 1
  fi
  mv -f "$part" "$dest"
  ls -lh "$dest"
  printf '%s  %s\n' "${digest%% *}" "$dest"
  exit 0
}

main "$@"
