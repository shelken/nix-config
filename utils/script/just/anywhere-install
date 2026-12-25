#!/usr/bin/env bash
set -euo pipefail
host="${1:?用法: anywhere-install <主机> <目标地址> [extra-files 目录]}"
target="${2:?用法: anywhere-install <主机> <目标地址> [extra-files 目录]}"
extra="${3:-}"

command -v nixos-anywhere >/dev/null || { echo "PATH 里没有 nixos-anywhere：先 nix develop" >&2; exit 1; }
[[ -z "$extra" || -d "$extra" ]] || { echo "extra-files 目录不存在: $extra" >&2; exit 1; }

key_file=$(nix eval --raw ".#nixosConfigurations.${host}.config" \
  --apply 'c: if (c ? sops) && (c.sops.age.keyFile or null) != null then toString c.sops.age.keyFile else ""')

merged_extra=""
if [[ -n "$extra" || -n "$key_file" ]]; then
  merged_extra=$(mktemp -d)
  trap 'rm -rf "$merged_extra"' EXIT

  if [[ -n "$extra" ]]; then
    cp -a "$extra"/. "$merged_extra"/
    find "$merged_extra" -name .DS_Store -delete
  fi
  chmod 755 "$merged_extra"

  if [[ -n "$key_file" && ! -f "$merged_extra/${key_file#/}" ]]; then
    command -v sops >/dev/null || { echo "PATH 里没有 sops：先 nix develop" >&2; exit 1; }
    command -v jq >/dev/null || { echo "PATH 里没有 jq：先 nix develop" >&2; exit 1; }
    secrets_path=$(nix eval --raw --impure --expr 'builtins.getFlake (toString ./.)' \
      --apply 'f: f.inputs.secrets.outPath')
    key=$(sops -d --output-type json "$secrets_path/sops/secrets/age.yaml" \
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
fi

eval_setting() {
  nix eval --raw ".#nixosConfigurations.${host}.config.nix.settings.$1" --apply 'builtins.concatStringsSep " "'
}
substituters=$(eval_setting substituters)
keys=$(eval_setting trusted-public-keys)
timeout=$(nix eval ".#nixosConfigurations.${host}.config.nix.settings.connect-timeout" 2>/dev/null || echo 5)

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
