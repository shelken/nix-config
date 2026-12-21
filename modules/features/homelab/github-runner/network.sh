anchor=com.apple/sakamoto-ci
tokenFile=/private/var/run/github-runner.pf
umask 077

release_pf() {
  /sbin/pfctl -a "$anchor" -F rules || echo "清理 Runner PF 规则失败" >&2
  if /sbin/pfctl -X "$token"; then
    /bin/rm -f "$tokenFile"
  fi
}

if ! /sbin/pfctl -sr | /usr/bin/grep -F 'anchor "com.apple/*"' >/dev/null; then
  echo "缺少 PF 默认锚点，拒绝启动 Runner" >&2
  exit 1
fi

token=""
if [[ -f "$tokenFile" ]]; then
  token=$(<"$tokenFile")
  if [[ "$token" =~ ^[0-9]+$ ]]; then
    references=$(/sbin/pfctl -s References)
    if ! /usr/bin/grep -Eq "[[:space:]]pfctl[[:space:]]+${token}[[:space:]]" <<< "$references"; then
      token=""
    fi
  else
    token=""
  fi
  if [[ -z "$token" ]]; then
    /bin/rm -f "$tokenFile"
  fi
fi
if [[ -z "$token" ]]; then
  token=$(/sbin/pfctl -E 2>&1 | /usr/bin/awk '$1 == "Token" && $2 == ":" { print $3 }')
  [[ "$token" =~ ^[0-9]+$ ]]
fi
trap release_pf EXIT
printf '%s\n' "$token" > "$tokenFile"
/sbin/pfctl -a "$anchor" -f "$rules"
