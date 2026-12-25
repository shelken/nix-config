#!/usr/bin/env bash
set -euo pipefail

timeout=${K8S_DEPLOY_TIMEOUT:-180}

all=()
managed=()
skipped=()
server=""
IFS= read -r -d '' k3s_nodes_expr <<'EOF' || true
cs: let
  names = builtins.filter (n: cs.${n}.config.services.k3s.enable) (builtins.attrNames cs);
  role = n: cs.${n}.config.services.k3s.role;
  comin = n: if (cs.${n}.config.services.comin.enable or false) then "1" else "0";
  sorted = builtins.filter (n: role n == "agent") names ++ builtins.filter (n: role n != "agent") names;
in builtins.concatStringsSep "\n" (map (n: "${role n} ${comin n} ${n}") sorted) + "\n"
EOF
while read -r role comin name; do
  [[ -n $name ]] || continue
  all+=("$name")
  if [[ $comin == 1 ]]; then
    skipped+=("$name")
  else
    managed+=("$name")
  fi
  [[ $role == server && -z $server ]] && server=$name
done < <(nix eval --raw .#nixosConfigurations --apply "$k3s_nodes_expr" 2>/dev/null)

[[ -n $server ]] || { echo "未找到 k3s server 节点" >&2; exit 1; }

if (($#)); then
  nodes=()
  for n in "${all[@]}"; do
    for a in "$@"; do [[ $a == "$n" ]] && nodes+=("$n"); done
  done
  for a in "$@"; do
    [[ " ${all[*]} " == *" $a "* ]] || { echo "不是 k3s 节点: $a（可选: ${all[*]}）" >&2; exit 1; }
  done
else
  nodes=("${managed[@]}")
  ((${#skipped[@]})) && echo "已跳过启用 comin 的节点: ${skipped[*]}"
fi

((${#nodes[@]})) || { echo "没有需要部署的 k3s 节点" >&2; exit 0; }

healthy() {
  ssh -o BatchMode=yes -o ConnectTimeout=5 "$1" '
    [ "$(systemctl is-active k3s)" = active ] &&
    [ "$(systemctl is-system-running)" = running ] &&
    [ "$(curl -s -m 3 localhost:10248/healthz)" = ok ]' 2>/dev/null &&
  [ "$(ssh -o BatchMode=yes -o ConnectTimeout=5 "root@${server}" \
    k3s kubectl --request-timeout=5s get node "$1" -o "'jsonpath={.status.conditions[?(@.type==\"Ready\")].status}'" 2>/dev/null)" = True ]
}

echo "部署顺序: ${nodes[*]}"
for n in "${nodes[@]}"; do
  echo "==> $n: 部署"
  "$(dirname "$0")/deploy-host.sh" "$n"
  echo "==> $n: 等待健康（最多 ${timeout}s）"
  deadline=$((SECONDS + timeout))
  until healthy "$n"; do
    if ((SECONDS >= deadline)); then
      echo "$n 不健康，停止。排查: ssh $n 'systemctl --failed; systemctl status k3s' && ssh root@$server 'k3s kubectl get node $n'" >&2
      exit 1
    fi
    sleep 5
  done
  echo "==> $n: 健康"
done
echo "全部完成: ${nodes[*]}"
