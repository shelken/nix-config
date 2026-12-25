#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: deploy-host <host> [--builder <build-host>] [--prep] [--bootstrap <ip>] [deploy-rs 参数...]" >&2
  exit 2
}

(($# >= 1)) || usage
host=$1
shift

builder=""
prep_only=false
bootstrap_ip=""
deploy_args=()
while (($#)); do
  case "$1" in
    --builder)
      (($# >= 2)) || usage
      builder=$2
      shift 2
      ;;
    --builder=*)
      builder=${1#--builder=}
      shift
      ;;
    --prep)
      prep_only=true
      shift
      ;;
    --bootstrap)
      (($# >= 2)) || usage
      bootstrap_ip=$2
      shift 2
      ;;
    --bootstrap=*)
      bootstrap_ip=${1#--bootstrap=}
      shift
      ;;
    *)
      deploy_args+=("$1")
      shift
      ;;
  esac
done

if [[ -n $bootstrap_ip && $prep_only == true ]]; then
  echo "deploy-host: --bootstrap 与 --prep 不能同时使用" >&2
  exit 2
fi

type=$(nix eval --raw --impure --expr "
  let hs = import ./hosts;
  in if builtins.hasAttr \"$host\" hs then hs.\"$host\".type else \"\"
" 2>/dev/null || true)

if [[ -n $bootstrap_ip ]]; then
  if [[ $type != nixos ]]; then
    echo "deploy-host: --bootstrap 仅支持 NixOS 主机，${host} 类型为 ${type:-未知}" >&2
    exit 1
  fi
  root_dev=$(nix eval --raw ".#nixosConfigurations.${host}.config.fileSystems.\"/\".device")
  if [[ $root_dev != "/dev/disk/by-label/nixos" ]]; then
    echo "deploy-host: --bootstrap 仅适用于根设备为 /dev/disk/by-label/nixos 的主机，${host} 当前为 ${root_dev}（请改用 just anywhere::install）" >&2
    exit 1
  fi
fi

if [[ -z $builder ]]; then
  builder=$(nix eval --impure --raw --expr "
    let hs = import ./hosts;
    in if builtins.hasAttr \"$host\" hs then (hs.\"$host\".buildHost or \"\") else \"\"
  " 2>/dev/null || true)
fi

self_host=$(hostname -s)
if [[ -n $builder && ${builder#*@} != "$self_host" ]]; then
  if [[ $builder == *@* ]]; then
    ssh_target=$builder
  else
    ssh_target="root@${builder}"
  fi
  echo "deploy-host: 使用 ${ssh_target} 构建 ${host}"
  out=$(nix build --eval-store auto --store "ssh-ng://${ssh_target}" \
    --no-link --print-out-paths \
    ".#deploy.nodes.${host}.profiles.system.path")
  nix copy --from "ssh-ng://${ssh_target}" --no-check-sigs "$out"
fi

if [[ $prep_only == true ]]; then
  IFS=$'\t' read -r target remote_build fast_conn < <(
    nix eval --raw ".#deploy.nodes.${host}" --apply '
      n: let
        p = n.profiles.system;
        h = n.hostname or "";
        u = p.sshUser or n.sshUser or "";
        t = if u != "" then "${u}@${h}" else h;
        rb = if (p.remoteBuild or n.remoteBuild or false) then "1" else "0";
        fc = if (p.fastConnection or n.fastConnection or false) then "1" else "0";
      in "${t}\t${rb}\t${fc}\n"'
  )
  attr=".#deploy.nodes.${host}.profiles.system.path"
  if [[ $remote_build == 1 && -z $builder ]]; then
    exec nix build --eval-store auto --store "ssh-ng://${target}" --no-link "$attr"
  fi
  out=$(nix build --no-link --print-out-paths "$attr")
  copy_args=(--to "ssh-ng://${target}" --no-check-sigs)
  [[ $fast_conn == 0 ]] && copy_args+=(--substitute-on-destination)
  exec nix copy "${copy_args[@]}" "$out"
fi

dry_run=false
for arg in ${deploy_args[@]+"${deploy_args[@]}"}; do
  [[ $arg == --dry-activate ]] && dry_run=true
done

key_file="" owner="" ssh_user="root"
if [[ $type == nixos ]]; then
  key_file=$(nix eval --raw ".#nixosConfigurations.${host}.config" \
    --apply 'c: if (c ? sops) && (c.sops.age.keyFile or null) != null then toString c.sops.age.keyFile else ""')
elif [[ $type == darwin ]]; then
  IFS=$'\t' read -r user key_file < <(
    nix eval --raw ".#darwinConfigurations.${host}.config.home-manager.users" --apply '
      us: let
        name = builtins.head (builtins.attrNames us);
        u = us.${name};
        kf = if (u ? sops) && (u.sops.age.keyFile or null) != null then toString u.sops.age.keyFile else "";
      in "${name}\t${kf}\n"
    '
  )
  owner=$user
  ssh_user=$user
fi

ssh_host=$host
ssh_opts=()
bootstrap_kh=""
if [[ -n $bootstrap_ip ]]; then
  bootstrap_kh=$(mktemp /tmp/deploy-bootstrap-kh.XXXXXX)
  trap 'rm -f "$bootstrap_kh"' EXIT
  ssh_host=$bootstrap_ip
  ssh -p 22 -o "UserKnownHostsFile=$bootstrap_kh" -o StrictHostKeyChecking=ask \
    "${ssh_user}@${ssh_host}" true
  ssh_opts=(-p 22 -o "UserKnownHostsFile=$bootstrap_kh" -o StrictHostKeyChecking=yes)
  deploy_args=(
    --hostname "$bootstrap_ip"
    --ssh-opts "-p 22 -o UserKnownHostsFile=$bootstrap_kh -o StrictHostKeyChecking=yes"
    --magic-rollback false
    --auto-rollback false
    ${deploy_args[@]+"${deploy_args[@]}"}
  )
fi

if [[ -n $key_file && $dry_run == false ]]; then
  secrets_path=$(nix eval --raw --impure --expr 'builtins.getFlake (toString ./.)' \
    --apply 'f: f.inputs.secrets.outPath')
  key=$(sops -d --output-type json "$secrets_path/sops/secrets/age.yaml" \
    | jq -er --arg host "$host" '.[$host] | select(type == "string" and length > 0)')
  expected_hash=$(printf '%s\n' "$key" | sha256sum | awk '{print $1}')
  remote_hash=$(ssh ${ssh_opts[@]+"${ssh_opts[@]}"} "${ssh_user}@${ssh_host}" \
    "test -f '$key_file' && sha256sum '$key_file' | awk '{print \$1}' || true")
  if [[ $remote_hash == "$expected_hash" ]]; then
    echo "deploy-host: ${host} 的 age 私钥已一致，跳过下发"
  else
    printf '%s\n' "$key" | ssh ${ssh_opts[@]+"${ssh_opts[@]}"} "${ssh_user}@${ssh_host}" \
      "umask 077; mkdir -p '${key_file%/*}' && cat > '$key_file' && chmod 600 '$key_file'${owner:+ && chown '$owner' '$key_file'}"
  fi
  unset key expected_hash remote_hash
fi

deploy --skip-checks ".#${host}" ${deploy_args[@]+"${deploy_args[@]}"}
