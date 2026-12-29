#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: anywhere-install <主机> <目标地址> [extra-files 目录]" >&2
  echo "      anywhere-install --stage-only <空输出目录> [--override-input <name> <uri>] <主机> [extra-files 目录]" >&2
  exit 2
}

stage_only_mode=false
stage_only=""
nix_args=()
while (($#)); do
  case "$1" in
    --stage-only)
      (($# >= 2)) && [[ -n "$2" ]] || usage
      stage_only_mode=true
      stage_only="$2"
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

if [[ ${#nix_args[@]} -gt 0 && "$stage_only_mode" != true ]]; then
  echo "anywhere-install: --override-input 仅可配合 --stage-only 使用" >&2
  exit 2
fi

host="${1:-}"
[[ -n "$host" ]] || usage
if [[ "$stage_only_mode" == true ]]; then
  extra="${2:-}"
  (($# <= 2)) || usage
  if [[ -e "$stage_only" || -L "$stage_only" ]]; then
    [[ -d "$stage_only" ]] || { echo "anywhere-install: --stage-only 目标不是目录: $stage_only" >&2; exit 1; }
    [[ -r "$stage_only" && -w "$stage_only" && -x "$stage_only" ]] || {
      echo "anywhere-install: --stage-only 目标目录权限不足（需读写执行）: $stage_only" >&2
      exit 1
    }
    stage_entries=""
    stage_entries=$(ls -A "$stage_only") || {
      echo "anywhere-install: 无法读取 --stage-only 目标目录: $stage_only" >&2
      exit 1
    }
    [[ -z "$stage_entries" ]] || { echo "anywhere-install: --stage-only 目标目录非空: $stage_only" >&2; exit 1; }
  fi
else
  target="${2:-}"
  [[ -n "$target" ]] || usage
  extra="${3:-}"
  (($# <= 3)) || usage
  command -v nixos-anywhere >/dev/null || { echo "PATH 里没有 nixos-anywhere：先 nix develop" >&2; exit 1; }
fi

if [[ -n "$extra" ]]; then
  [[ -d "$extra" ]] || { echo "anywhere-install: extra-files 目录不存在: $extra" >&2; exit 1; }
  extra=$(cd -P "$extra" && pwd -P)
  [[ "$extra" != "/" ]] || { echo "anywhere-install: extra-files 目录不能为 /" >&2; exit 1; }
fi

command -v jq >/dev/null || { echo "PATH 里没有 jq：先 nix develop" >&2; exit 1; }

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
  in {
    impermanence = imp;
    inherit persistDir;
    secretsPath = n._module.specialArgs.inputs.secrets.outPath;
    keyFile = if (c ? sops) && (c.sops.age.keyFile or null) != null then toString c.sops.age.keyFile else "";
    persistDirs = map (d: d.directory) p.directories;
    persistFiles = map (f: f.file) p.files;
    persistentMounts = builtins.filter (name: isPersistentMount name c.fileSystems.${name}) (builtins.attrNames c.fileSystems);
    substituters = builtins.concatStringsSep " " c.nix.settings.substituters;
    trustedPublicKeys = builtins.concatStringsSep " " c.nix.settings.trusted-public-keys;
    connectTimeout = c.nix.settings.connect-timeout or 5;
  }
')

impermanence=$(jq -r '.impermanence' <<< "$host_meta")
persist_dir=$(jq -r '.persistDir' <<< "$host_meta")
secrets_path=$(jq -r '.secretsPath' <<< "$host_meta")
key_file=$(jq -r '.keyFile' <<< "$host_meta")
substituters=$(jq -r '.substituters' <<< "$host_meta")
keys=$(jq -r '.trustedPublicKeys' <<< "$host_meta")
timeout=$(jq -r '.connectTimeout' <<< "$host_meta")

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

file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

is_declared_persisted() {
  local path="$1" f d
  [[ -n "$key_file" && "${persist_dir%/}${path}" == "$key_file" ]] && return 0
  for f in ${persist_files[@]+"${persist_files[@]}"}; do
    [[ "$path" == "$f" ]] && return 0
  done
  for d in ${persist_dirs[@]+"${persist_dirs[@]}"}; do
    [[ "$path" == "${d%/}/"* ]] && return 0
  done
  return 1
}

is_on_persistent_mount() {
  local path="$1" m
  for m in ${persistent_mounts[@]+"${persistent_mounts[@]}"}; do
    [[ "$path" == "${m%/}/"* ]] && return 0
  done
  return 1
}

restore_dirs=()
restore_modes=()

copy_extra_entry() {
  local rel="$1" prefix_dir="$2" dest_rel="$3"
  local dst_cur="$merged_extra" src_cur="$extra" rel_dir part
  local -a pparts parts
  if [[ -n "$prefix_dir" ]]; then
    IFS='/' read -ra pparts <<< "$prefix_dir"
    for part in "${pparts[@]}"; do
      dst_cur="$dst_cur/$part"
      [[ -d "$dst_cur" ]] || install -d -m 755 "$dst_cur"
    done
  fi
  if [[ "$rel" == */* ]]; then
    rel_dir="${rel%/*}"
    IFS='/' read -ra parts <<< "$rel_dir"
    for part in "${parts[@]}"; do
      src_cur="$src_cur/$part"
      dst_cur="$dst_cur/$part"
      if [[ ! -d "$dst_cur" ]]; then
        install -d -m 700 "$dst_cur"
        restore_dirs+=("$dst_cur")
        restore_modes+=("$(file_mode "$src_cur")")
      fi
    done
  fi
  if [[ -e "$merged_extra/$dest_rel" || -L "$merged_extra/$dest_rel" ]]; then
    echo "anywhere-install: extra-files 中存在冲突目标路径 /${dest_rel}" >&2
    exit 1
  fi
  cp -a "$extra/$rel" "$merged_extra/$dest_rel"
}

merged_extra=""
if [[ -n "$extra" || -n "$key_file" ]]; then
  merged_extra=$(mktemp -d)
  trap 'chmod -R u+w "$merged_extra" 2>/dev/null || true; rm -rf "$merged_extra"' EXIT
  chmod 755 "$merged_extra"

  if [[ -n "$extra" ]]; then
    if [[ -z "$(find "$extra" \( -type f -o -type l \) ! -name .DS_Store -print -quit)" ]]; then
      echo "anywhere-install: extra-files 目录为空: $extra" >&2
      exit 1
    fi
    while IFS= read -r -d '' dir; do
      if [[ -z "$(find "$dir" \( -type f -o -type l \) ! -name .DS_Store -print -quit)" ]]; then
        echo "anywhere-install: extra-files 中存在空目录 /${dir#"$extra"/}" >&2
        exit 1
      fi
    done < <(find "$extra" -mindepth 1 -depth -type d -print0)

    if [[ "$impermanence" == "true" ]]; then
      persist_prefix="${persist_dir%/}"
      while IFS= read -r -d '' entry; do
        rel="${entry#"$extra"/}"
        abs="/${rel}"
        if [[ "$abs" == "${persist_prefix}/"* ]]; then
          inner="/${abs#"${persist_prefix}/"}"
          if ! is_declared_persisted "$inner"; then
            echo "anywhere-install: ${host} 的 extra-files 中 ${abs} 对应的 ${inner} 未在 impermanence 中声明持久化" >&2
            exit 1
          fi
          copy_extra_entry "$rel" "" "$rel"
        elif is_declared_persisted "$abs"; then
          dest_rel="${persist_prefix#/}/${rel}"
          echo "anywhere-install: 易失根映射 ${abs} -> /${dest_rel}" >&2
          copy_extra_entry "$rel" "${persist_prefix#/}" "$dest_rel"
        elif is_on_persistent_mount "$abs"; then
          copy_extra_entry "$rel" "" "$rel"
        else
          echo "anywhere-install: ${host} 已启用易失根，extra-files 中的 ${abs} 未声明持久化且不在独立持久挂载点下，首次重启会被清空" >&2
          exit 1
        fi
      done < <(find "$extra" \( -type f -o -type l \) ! -name .DS_Store -print0)
    else
      cp -a "$extra"/. "$merged_extra"/
      chmod -R u+w "$merged_extra"
      find "$merged_extra" -name .DS_Store -delete
      while IFS= read -r -d '' dir; do
        rel_dir="${dir#"$extra"/}"
        [[ -d "$merged_extra/$rel_dir" ]] && chmod "$(file_mode "$dir")" "$merged_extra/$rel_dir"
      done < <(find "$extra" -mindepth 1 -depth -type d -print0)
    fi
  fi

  if [[ -n "$key_file" && ! -f "$merged_extra/${key_file#/}" ]]; then
    age_file="${secrets_path}/sops/secrets/age.yaml"
    [[ -f "$age_file" ]] || {
      echo "anywhere-install: 缺少 ${age_file}，无法自动注入 ${key_file}（离线预检可在 extra-files 中提供密钥文件）" >&2
      exit 1
    }
    command -v sops >/dev/null || { echo "PATH 里没有 sops：先 nix develop" >&2; exit 1; }
    key=$(sops -d --output-type json "$age_file" \
      | jq -er --arg host "$host" '.[$host] | select(type == "string" and length > 0)')

    rel_key="${key_file#/}"
    rel_dir="${rel_key%/*}"
    cur="$merged_extra"
    IFS='/' read -ra parts <<< "$rel_dir"
    for ((i = 0; i < ${#parts[@]}; i++)); do
      cur="$cur/${parts[i]}"
      if ((i == ${#parts[@]} - 1)); then
        install -d -m 700 "$cur"
      else
        install -d -m 755 "$cur"
      fi
    done
    install -m 600 /dev/null "$merged_extra/$rel_key"
    printf '%s\n' "$key" > "$merged_extra/$rel_key"
    unset key
  fi

  for ((i = ${#restore_dirs[@]} - 1; i >= 0; i--)); do
    chmod "${restore_modes[$i]}" "${restore_dirs[$i]}"
  done
fi

if [[ "$stage_only_mode" == true ]]; then
  [[ -d "$stage_only" ]] || install -d -m 755 "$stage_only"
  if [[ -n "$merged_extra" ]]; then
    cp -a "$merged_extra"/. "$stage_only"/
  fi
  exit 0
fi

ssh_opts=(-o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o LogLevel=ERROR)
ssh "${ssh_opts[@]}" "root@${target}" '[ "$(hostname)" = nixos-installer ]' ||
  { echo "$target 不在 nixos-anywhere 安装环境里：先跑阶段一 kexec" >&2; exit 1; }
ssh "${ssh_opts[@]}" "root@${target}" "mkdir -p ~/.config/nix && cat > ~/.config/nix/nix.conf" <<EOF
substituters = ${substituters}
trusted-public-keys = ${keys}
connect-timeout = ${timeout}
EOF
echo "安装环境 substituters: $(ssh "${ssh_opts[@]}" "root@${target}" 'nix config show substituters')" >&2

args=(-f ".#${host}" --target-host "root@${target}" --build-on remote
  --no-use-machine-substituters --phases "${PHASES:-disko,install,reboot}")
[[ -n "$merged_extra" ]] && args+=(--extra-files "$merged_extra")
nixos-anywhere "${args[@]}"
