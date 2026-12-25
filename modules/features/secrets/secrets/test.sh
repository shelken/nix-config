#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin" "$work/home"

cat >"$work/bin/op" <<'EOF'
#!/usr/bin/env bash
echo "call token=${OP_SERVICE_ACCOUNT_TOKEN-<unset>}" >>"$FAKE_LOG"
[[ -n ${FAKE_OP_FAIL-} ]] && { echo "[ERROR] 2026/01/01 00:00:00 network is unreachable" >&2; exit 1; }
files=()
while [[ $1 != -- ]]; do
  [[ $1 == --env-file=* ]] && files+=("${1#--env-file=}")
  shift
done
shift
for f in "${files[@]}"; do
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || continue
    key=${BASH_REMATCH[2]} val=${BASH_REMATCH[3]}
    val=${val#\"} val=${val%\"}
    if [[ $val == op://* ]]; then
      IFS=/ read -r _ _ vault item _ <<<"$val"
      for v in ${FAKE_MISSING_VAULTS-}; do
        [[ $v == "$vault" ]] && { echo "[ERROR] 2026/01/01 00:00:00 \"$vault\" isn't a vault in this account. Specify the vault with its ID or name." >&2; exit 1; }
      done
      for i in ${FAKE_MISSING_ITEMS-}; do
        [[ $i == "$item" ]] && { echo "[ERROR] 2026/01/01 00:00:00 could not resolve item UUID for item $item: could not find item $item in vault abc123" >&2; exit 1; }
      done
      val=${FAKE_VALUE_PREFIX-}"$vault/$item 的值"
    fi
    case " ${FAKE_DROP_KEYS-} " in *" $key "*) continue ;; esac
    export "$key=$val"
  done <"$f"
done
exec "$@"
EOF
chmod +x "$work/bin/op"

base="$work/base.env"
overlay="$work/home/.specific.zsh"
token="$work/token"
echo "tok-secret" >"$token"

pass=0
fail=0

check() {
  local name=$1 want=$2 got rc=0
  shift 2
  local envs=()
  while [[ $1 != -- ]]; do
    envs+=("$1")
    shift
  done
  shift
  : >"$work/log"
  got=$(env -i PATH="$work/bin:/usr/bin:/bin" HOME="$work/home" FAKE_LOG="$work/log" \
    SEC_RUN_BASE="$base" SEC_RUN_TOKEN_FILE="$token" \
    "${envs[@]}" zsh -f "$here/sec-run.zsh" "$@" 2>&1) || rc=$?
  got+=$'\n'"rc=$rc"
  if [[ $got == "$want" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$name" "${want//$'\n'/$'\n'        }" "${got//$'\n'/$'\n'        }"
  fi
}

probe='for k in "$@"; do eval "v=\${$k-<unset>}"; echo "$k=$v"; done'
P=(sh -c "$probe" _)

printf 'A=op://Agent/ItemA/credential\nB=op://Agent/ItemB/credential\n' >"$base"
rm -f "$overlay"

check "全部解析" $'A=Agent/ItemA 的值\nB=Agent/ItemB 的值\nrc=0' -- "${P[@]}" A B
check "解析完成后设置 SEC_RUN_LOADED" $'SEC_RUN_LOADED=1\nrc=0' -- "${P[@]}" SEC_RUN_LOADED
check "已有 SEC_RUN_LOADED 时跳过 op 直接 exec" \
  $'op=not-called\nargs=x y  z\nrc=5' \
  SEC_RUN_LOADED=1 -- sh -c 'test ! -s "$1" && echo "op=not-called"; echo "args=$2 $3"; exit 5' _ "$work/log" x "y  z"
check "参数与退出码原样传递" $'x y  z\nrc=7' -- sh -c 'echo "$1 $2"; exit 7' _ x "y  z"
check "token 不进入目标命令" $'OP_SERVICE_ACCOUNT_TOKEN=<unset>\nrc=0' -- "${P[@]}" OP_SERVICE_ACCOUNT_TOKEN
check "token 交给 op" $'call token=tok-secret\nrc=0' -- cat "$work/log"
printf 'export FALLBACK_VAR="from-specific"\n' >"$overlay"
check "无 token 文件且未设环境变量时跳过 op 并加载覆盖层" \
  $'FALLBACK_VAR=from-specific\nop=not-called\nrc=0' \
  SEC_RUN_TOKEN_FILE="$work/none" -- sh -c 'echo "FALLBACK_VAR=${FALLBACK_VAR-<unset>}"; test ! -s "$1" && echo "op=not-called"' _ "$work/log"
rm -f "$overlay"
check "无 token 文件但传入环境变量 token 时仍调用 op" \
  $'call token=env-tok\nrc=0' \
  SEC_RUN_TOKEN_FILE="$work/none" OP_SERVICE_ACCOUNT_TOKEN="env-tok" -- cat "$work/log"
check "值含空格等号换行" $'A=x = y\nz:Agent/ItemA 的值\nrc=0' FAKE_VALUE_PREFIX=$'x = y\nz:' -- "${P[@]}" A

check "op 没给出最后一个变量也算成功" $'A=Agent/ItemA 的值\nB=<unset>\nrc=0' FAKE_DROP_KEYS=B -- "${P[@]}" A B
check "条目不存在：跳过并警告" \
  $'⚠️ [sec-run] 跳过无法解析的引用 op://Agent/ItemB/（变量: B）\nA=Agent/ItemA 的值\nB=<unset>\nrc=0' \
  FAKE_MISSING_ITEMS=ItemB -- "${P[@]}" A B
check "两个条目都不存在" \
  $'⚠️ [sec-run] 跳过无法解析的引用 op://Agent/ItemA/（变量: A）\n⚠️ [sec-run] 跳过无法解析的引用 op://Agent/ItemB/（变量: B）\nA=<unset>\nB=<unset>\nrc=0' \
  FAKE_MISSING_ITEMS="ItemA ItemB" -- "${P[@]}" A B
check "无法识别的错误：失败且不运行命令" \
  $'[ERROR] 2026/01/01 00:00:00 network is unreachable\nrc=1' \
  FAKE_OP_FAIL=1 -- "${P[@]}" A

printf 'export B="op://Other/ItemX/credential"\nC=plain value\nA="op://Agent/ItemC/credential"\n' >"$overlay"

check "覆盖层覆盖基座，明文原样" $'A=Agent/ItemC 的值\nB=Other/ItemX 的值\nC=plain value\nrc=0' -- "${P[@]}" A B C
check "vault 不可见：跳过该 vault 的全部引用，回落到基座" \
  $'⚠️ [sec-run] 跳过无法解析的引用 op://Other/（变量: B）\nA=Agent/ItemC 的值\nB=Agent/ItemB 的值\nC=plain value\nrc=0' \
  FAKE_MISSING_VAULTS=Other -- "${P[@]}" A B C
check "覆盖层条目不存在：回落到基座" \
  $'⚠️ [sec-run] 跳过无法解析的引用 op://Agent/ItemC/（变量: A）\nA=Agent/ItemA 的值\nB=Other/ItemX 的值\nrc=0' \
  FAKE_MISSING_ITEMS=ItemC -- "${P[@]}" A B

rm -f "$overlay"
check "无参数：用法" $'Usage: sec-run <command> [args...]\nrc=1' --

mkdir -p "$work/wrap-store" "$work/wrap-real"
ln -s "$work/wrap-store" "$work/wrap-link"
cat >"$work/wrap-real/demo" <<'EOF'
#!/bin/sh
echo "real:$1:$2"
exit 9
EOF
chmod +x "$work/wrap-real/demo"
cat >"$work/fake-sec-run" <<'EOF'
#!/bin/sh
echo "sec-run"
exec "$@"
EOF
chmod +x "$work/fake-sec-run"
cat >"$work/sec-wrapper" <<EOF
#!$(command -v zsh) -f
SEC_WRAPPER_DIR='$work/wrap-link'
SEC_RUN_BIN='$work/fake-sec-run'
$(cat "$here/sec-wrapper.zsh")
EOF
chmod +x "$work/sec-wrapper"
ln -s "$work/sec-wrapper" "$work/wrap-store/demo"

check_wrapper() {
  local name=$1 want=$2 path_val=$3 got rc=0
  shift 3
  got=$(env -i PATH="$path_val" "$@" 2>&1) || rc=$?
  got+=$'\n'"rc=$rc"
  if [[ $got == "$want" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$name" "${want//$'\n'/$'\n'        }" "${got//$'\n'/$'\n'        }"
  fi
}

check_wrapper "wrapper 通过软链转发真实命令与参数" \
  $'sec-run\nreal:a b:c\nrc=9' \
  "$work/wrap-link:$work/wrap-real" \
  "$work/wrap-link/demo" "a b" c
check_wrapper "wrapper 通过 store 目录调用不递归回软链目录" \
  $'sec-run\nreal:x y:z\nrc=9' \
  "$work/wrap-link:$work/wrap-store:$work/wrap-real" \
  "$work/wrap-store/demo" "x y" z
check_wrapper "wrapper 找不到真实命令返回 127" \
  $'demo: command not found\nrc=127' \
  "$work/wrap-link" \
  "$work/wrap-link/demo"

mkdir -p "$work/wrap-env"
printf "export DEMO_HARNESS='pi'\n" >"$work/wrap-env/envdemo"
cat >"$work/wrap-real/envdemo" <<'EOF'
#!/bin/sh
echo "env:${DEMO_HARNESS-<unset>}:$1"
EOF
chmod +x "$work/wrap-real/envdemo"
cat >"$work/sec-wrapper-env" <<EOF
#!$(command -v zsh) -f
SEC_WRAPPER_DIR='$work/wrap-link'
SEC_WRAPPER_ENV_DIR='$work/wrap-env'
SEC_RUN_BIN='$work/fake-sec-run'
$(cat "$here/sec-wrapper.zsh")
EOF
chmod +x "$work/sec-wrapper-env"
ln -s "$work/sec-wrapper-env" "$work/wrap-store/envdemo"

check_wrapper "wrapper 按命令名注入环境变量并覆盖已有值" \
  $'sec-run\nenv:pi:arg1\nrc=0' \
  "$work/wrap-link:$work/wrap-real" \
  /usr/bin/env DEMO_HARNESS=old "$work/wrap-link/envdemo" arg1

echo "pass=$pass fail=$fail"
((fail == 0))
