#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: anywhere-extract-extra [--ssh-port <端口>] [--source-root <本地源目录> [--override-input <name> <uri>]] <主机> <目标地址> <空输出目录> [额外路径...]" >&2
  exit 2
}

ssh_port=""
source_root=""
nix_args=()
while (($#)); do
  case "$1" in
    --ssh-port)
      (($# >= 2)) && [[ -n "$2" ]] || usage
      ssh_port="$2"
      shift 2
      ;;
    --source-root)
      (($# >= 2)) && [[ -n "$2" ]] || usage
      source_root="$2"
      shift 2
      ;;
    --override-input)
      (($# >= 3)) && [[ -n "$2" && -n "$3" ]] || usage
      nix_args+=(--override-input "$2" "$3")
      shift 3
      ;;
    --help | -h)
      usage
      ;;
    --)
      shift
      break
      ;;
    -*)
      usage
      ;;
    *)
      break
      ;;
  esac
done

if [[ ${#nix_args[@]} -gt 0 && -z "$source_root" ]]; then
  echo "anywhere-extract-extra: --override-input 仅可配合 --source-root 使用" >&2
  exit 2
fi

if [[ -n "$ssh_port" ]]; then
  if ! [[ "$ssh_port" =~ ^[0-9]+$ ]] || ((ssh_port < 1 || ssh_port > 65535)); then
    echo "anywhere-extract-extra: 无效的 SSH 端口: $ssh_port" >&2
    exit 2
  fi
fi

(($# >= 3)) || usage
host="$1"
target="$2"
out_dir="$3"
shift 3
raw_extras=("$@")

[[ -n "$host" && -n "$target" && -n "$out_dir" ]] || usage

if [[ -e "$out_dir" || -L "$out_dir" ]]; then
  [[ -d "$out_dir" ]] || {
    echo "anywhere-extract-extra: 输出目标不是目录: $out_dir" >&2
    exit 1
  }
  [[ -r "$out_dir" && -w "$out_dir" && -x "$out_dir" ]] || {
    echo "anywhere-extract-extra: 输出目录权限不足（需读写执行）: $out_dir" >&2
    exit 1
  }
  out_real=$(cd -P "$out_dir" && pwd -P)
  [[ "$out_real" != "/" ]] || {
    echo "anywhere-extract-extra: 输出目录不能为 /" >&2
    exit 1
  }
  out_entries=$(ls -A "$out_dir") || {
    echo "anywhere-extract-extra: 无法读取输出目录: $out_dir" >&2
    exit 1
  }
  [[ -z "$out_entries" ]] || {
    echo "anywhere-extract-extra: 输出目录非空: $out_dir" >&2
    exit 1
  }
else
  if [[ "$out_dir" =~ ^/+$ ]]; then
    echo "anywhere-extract-extra: 输出目录不能为 /" >&2
    exit 1
  fi
fi

if [[ -n "$source_root" ]]; then
  [[ -d "$source_root" ]] || {
    echo "anywhere-extract-extra: --source-root 目录不存在: $source_root" >&2
    exit 1
  }
  source_root=$(cd -P "$source_root" && pwd -P)
fi

normalize_extra_path() {
  local p="$1" seg out=""
  local -a segs=()
  [[ -n "$p" ]] || return 1
  [[ "$p" == /* ]] || p="/$p"
  IFS='/' read -ra segs <<< "$p"
  for seg in ${segs[@]+"${segs[@]}"}; do
    [[ -z "$seg" || "$seg" == "." ]] && continue
    [[ "$seg" == ".." ]] && return 1
    out+="/$seg"
  done
  [[ -n "$out" ]] || return 1
  printf '%s\n' "$out"
}

extra_paths=()
for raw in ${raw_extras[@]+"${raw_extras[@]}"}; do
  norm=$(normalize_extra_path "$raw") || {
    echo "anywhere-extract-extra: 非法的额外路径: $raw" >&2
    exit 1
  }
  dup=false
  for existing in ${extra_paths[@]+"${extra_paths[@]}"}; do
    [[ "$existing" == "$norm" ]] && {
      dup=true
      break
    }
  done
  [[ "$dup" == true ]] || extra_paths+=("$norm")
done

command -v jq >/dev/null || {
  echo "PATH 里没有 jq：先 nix develop" >&2
  exit 1
}

host_meta=$(nix eval --json ${nix_args[@]+"${nix_args[@]}"} ".#nixosConfigurations.${host}" --apply '
  n:
  let
    c = n.config;
    imp = c.shelken.impermanence.enable or false;
    persistMap = if imp then (c.environment.persistence or { }) else { };
    persistKeys = builtins.attrNames persistMap;
    persistDir = if persistKeys != [ ] then builtins.head persistKeys else "/persist";
    p = persistMap.${persistDir} or { directories = [ ]; files = [ ]; };
    badFsTypes = [ "tmpfs" "ramfs" "iso9660" "devtmpfs" "proc" "sysfs" ];
    isPersistentMount = name: fs:
      name != "/"
      && name != persistDir
      && !(builtins.elem (fs.fsType or "") badFsTypes)
      && !(builtins.elem "ro" (fs.options or [ ]));
    hostKeyPaths =
      if (c.services.openssh.enable or false) then
        builtins.concatMap (k: [ k.path "${k.path}.pub" ]) (c.services.openssh.hostKeys or [ ])
      else
        [ ];
    persistDirs = map (d: d.directory) p.directories;
    persistFiles = map (f: f.file) p.files;
    rawDefaults =
      [ "/etc/machine-id" ]
      ++ hostKeyPaths
      ++ persistFiles
      ++ (if (c.services.k3s.enable or false) then [ "/etc/rancher/node/password" ] else [ ])
      ++ (if (c.services.tailscale.enable or false) then [ "/var/lib/tailscale/tailscaled.state" ] else [ ]);
    defaultPaths = builtins.attrNames (builtins.listToAttrs (map (path: { name = path; value = true; }) rawDefaults));
  in {
    impermanence = imp;
    inherit persistDir persistDirs persistFiles defaultPaths;
    keyFile = if (c ? sops) && (c.sops.age.keyFile or null) != null then toString c.sops.age.keyFile else "";
    persistentMounts = builtins.filter (name: isPersistentMount name c.fileSystems.${name}) (builtins.attrNames c.fileSystems);
  }
')

impermanence=$(jq -r '.impermanence' <<< "$host_meta")
persist_dir=$(jq -r '.persistDir' <<< "$host_meta")
key_file=$(jq -r '.keyFile' <<< "$host_meta")

persist_dirs=()
while IFS= read -r line; do
  [[ -n "$line" ]] && persist_dirs+=("$line")
done < <(jq -r '.persistDirs[]' <<< "$host_meta")

persist_files=()
while IFS= read -r line; do
  [[ -n "$line" ]] && persist_files+=("$line")
done < <(jq -r '.persistFiles[]' <<< "$host_meta")

persistent_mounts=()
while IFS= read -r line; do
  [[ -n "$line" ]] && persistent_mounts+=("$line")
done < <(jq -r '.persistentMounts[]' <<< "$host_meta")

default_paths=()
while IFS= read -r line; do
  [[ -n "$line" ]] && default_paths+=("$line")
done < <(jq -r '.defaultPaths[]' <<< "$host_meta")

is_declared_persisted() {
  local path="$1" f d
  [[ -n "$key_file" && "${persist_dir%/}${path}" == "$key_file" ]] && return 0
  for f in ${persist_files[@]+"${persist_files[@]}"}; do
    [[ "$path" == "$f" ]] && return 0
  done
  for d in ${persist_dirs[@]+"${persist_dirs[@]}"}; do
    [[ "$path" == "$d" || "$path" == "${d%/}/"* ]] && return 0
  done
  return 1
}

is_on_persistent_mount() {
  local path="$1" m
  for m in ${persistent_mounts[@]+"${persistent_mounts[@]}"}; do
    [[ "$path" == "$m" || "$path" == "${m%/}/"* ]] && return 0
  done
  return 1
}

if [[ "$impermanence" == "true" && ${#extra_paths[@]} -gt 0 ]]; then
  persist_prefix="${persist_dir%/}"
  for abs in "${extra_paths[@]}"; do
    if [[ "$abs" == "${persist_prefix}/"* ]]; then
      inner="/${abs#"${persist_prefix}/"}"
      if ! is_declared_persisted "$inner"; then
        echo "anywhere-extract-extra: ${host} 的额外路径 ${abs} 对应的 ${inner} 未在 impermanence 中声明持久化" >&2
        exit 1
      fi
    elif ! is_declared_persisted "$abs" && ! is_on_persistent_mount "$abs"; then
      echo "anywhere-extract-extra: ${host} 已启用易失根，额外路径 ${abs} 未声明持久化且不在独立持久挂载点下" >&2
      exit 1
    fi
  done
fi

dedup_defaults=()
for p in ${default_paths[@]+"${default_paths[@]}"}; do
  in_extra=false
  for e in ${extra_paths[@]+"${extra_paths[@]}"}; do
    [[ "$p" == "$e" ]] && {
      in_extra=true
      break
    }
  done
  [[ "$in_extra" == true ]] || dedup_defaults+=("$p")
done

def_count=${#dedup_defaults[@]}
all_paths=()
if ((def_count > 0)); then
  all_paths+=("${dedup_defaults[@]}")
fi
if ((${#extra_paths[@]} > 0)); then
  all_paths+=("${extra_paths[@]}")
fi

extract_script='
set -eu
src_root=$1
def_count=$2
shift 2
tmp_list=$(mktemp)
tmp_dirs=$(mktemp)
tmp_found=$(mktemp)
trap "rm -f \"$tmp_list\" \"$tmp_dirs\" \"$tmp_found\"" EXIT
mode_of() {
  stat -c "%a" "$1" 2>/dev/null || stat -f "%Lp" "$1"
}
record_parents() {
  cur=$1
  while [ "${cur#*/}" != "$cur" ]; do
    cur=${cur%/*}
    if ! grep -Fxq -- "$cur" "$tmp_dirs"; then
      printf "%s\n" "$cur" >> "$tmp_dirs"
      if [ -d "${src_root%/}/${cur}" ] && [ ! -L "${src_root%/}/${cur}" ]; then
        printf "%s\t%s\n" "$(mode_of "${src_root%/}/${cur}")" "$cur"
      fi
    fi
  done
}
i=0
for p in "$@"; do
  rel=${p#/}
  full="${src_root%/}/${rel}"
  if [ -d "$full" ] && [ ! -L "$full" ]; then
    find "$full" \( -type f -o -type l \) ! -name .DS_Store -print > "$tmp_found"
    if [ ! -s "$tmp_found" ]; then
      if [ "$i" -lt "$def_count" ]; then
        printf "anywhere-extract-extra: 跳过源端为空的可选目录: %s\n" "$p" >&2
      else
        printf "anywhere-extract-extra: 显式指定的额外目录不包含普通文件或软链: %s\n" "$p" >&2
        exit 1
      fi
    else
      while IFS= read -r entry; do
        sub_rel=${entry#"${src_root%/}/"}
        printf "%s\000" "$sub_rel" >> "$tmp_list"
        record_parents "$sub_rel"
      done < "$tmp_found"
    fi
  elif [ -e "$full" ] || [ -L "$full" ]; then
    printf "%s\000" "$rel" >> "$tmp_list"
    record_parents "$rel"
  elif [ "$i" -lt "$def_count" ]; then
    printf "anywhere-extract-extra: 跳过源端不存在的可选路径: %s\n" "$p" >&2
  else
    printf "anywhere-extract-extra: 源端缺少显式指定的额外路径: %s\n" "$p" >&2
    exit 1
  fi
  i=$((i + 1))
done
if [ ! -s "$tmp_list" ]; then
  printf "anywhere-extract-extra: 源端未找到任何可提取文件\n" >&2
  exit 1
fi
printf "\n"
COPYFILE_DISABLE=1 tar -C "$src_root" --null -T "$tmp_list" -cf -
'

sh_quote() {
  local s="$1"
  s=${s//\'/\'\\\'\'}
  printf "'%s'" "$s"
}

stage_dir=$(mktemp -d)
modes_file=$(mktemp)
trap 'find "$stage_dir" -type d -exec chmod u+w {} + 2>/dev/null || true; rm -rf "$stage_dir" "$modes_file"' EXIT
chmod 755 "$stage_dir"

run_stream() {
  if [[ -n "$source_root" ]]; then
    sh -c "$extract_script" _ "$source_root" "$def_count" ${all_paths[@]+"${all_paths[@]}"}
  else
    local ssh_target="$target" remote_cmd p
    local -a ssh_opts=(-o LogLevel=ERROR)
    [[ "$ssh_target" == *@* ]] || ssh_target="root@${ssh_target}"
    [[ -n "$ssh_port" ]] && ssh_opts+=(-p "$ssh_port")
    remote_cmd="sh -c $(sh_quote "$extract_script") _ / $(sh_quote "$def_count")"
    for p in ${all_paths[@]+"${all_paths[@]}"}; do
      remote_cmd+=" $(sh_quote "$p")"
    done
    ssh "${ssh_opts[@]}" "$ssh_target" "$remote_cmd"
  fi
}

run_stream | {
  seen_end=false
  while IFS= read -r line; do
    if [[ -z "$line" ]]; then
      seen_end=true
      break
    fi
    printf '%s\n' "$line" >> "$modes_file"
  done
  [[ "$seen_end" == true ]] || exit 1
  tar -C "$stage_dir" -xpf -
}

find "$stage_dir" -type d -exec chmod u+w {} +

if [[ -d "$out_dir" ]]; then
  chmod go-w "$out_dir"
else
  install -d -m 755 "$out_dir"
fi
cp -a "$stage_dir"/. "$out_dir"/

if [[ -s "$modes_file" ]]; then
  while IFS=$'\t' read -r mode dir_rel; do
    if [[ -d "$out_dir/$dir_rel" && ! -L "$out_dir/$dir_rel" ]]; then
      chmod "$mode" "$out_dir/$dir_rel"
    fi
  done < <(awk -F'\t' '{ t = $2; n = gsub(/\//, "/", t); print n "\t" $0 }' "$modes_file" | sort -rn -k1,1 | cut -f2-)
fi

for sys_dir in etc etc/ssh etc/rancher etc/rancher/node var var/lib; do
  if [[ -d "$out_dir/$sys_dir" && ! -L "$out_dir/$sys_dir" ]]; then
    chmod 755 "$out_dir/$sys_dir"
  fi
done
