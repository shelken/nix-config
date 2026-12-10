#!/usr/bin/env bash

platforms() {
  local f
  for f in "$TEMPLATES_DIR"/*.yaml; do
    f=${f##*/}
    printf '  %s\n' "${f%.yaml}"
  done
}

usage() {
  cat >&2 <<EOF
用法: singbox-config <平台> [--print] [--push <主机>]

  singbox-config mac                   生成订阅 URL，写进剪切板
  singbox-config ios --print           生成订阅 URL，直接打印到标准输出
  singbox-config router --push hk1box  生成订阅 URL，推到主机并立即拉取，打印结果

平台（templates/ 下的文件名）:
$(platforms)

模板里的 {{ op://... }} 由 1Password 填充，私密值只落在临时目录，退出即删。
订阅服务地址取 secrets.nix 的 vars/default.nix（mainDomain），拼成 https://subs.<main-domain>。
EOF
  exit 2
}

platform=""
push_host=""
print_url=0
while (($#)); do
  case $1 in
    --push)
      (($# >= 2)) || usage
      push_host=$2
      shift 2
      ;;
    --print)
      print_url=1
      shift
      ;;
    -h | --help) usage ;;
    -*) usage ;;
    *)
      [[ -z $platform ]] || usage
      platform=$1
      shift
      ;;
  esac
done

template="$TEMPLATES_DIR/$platform.yaml"
[[ -n $platform && -f $template ]] || usage

if [[ -z ${MAIN_DOMAIN:-} ]]; then
  echo "缺少 MAIN_DOMAIN 环境变量" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
yaml="$work/$platform.yaml"

echo "→ 填充模板：$template" >&2
env -u OP_SERVICE_ACCOUNT_TOKEN op inject -i "$template" -o "$yaml"
chmod 600 "$yaml"

# 不跑 sbtools check：那一步要启动 sing-box 内核，本机没装就报「启动内核失败（sing-box）」。
echo "→ 生成订阅 URL" >&2
url=$(mise exec -- sbtools encode -s "https://subs.$MAIN_DOMAIN" -c "$yaml" | tail -n 1)

if ((print_url)); then
  printf '%s\n' "$url"
fi

if [[ -z $push_host ]]; then
  ((print_url)) || echo "✓ 已写入剪切板" >&2
  exit 0
fi

echo "→ 推送到 $push_host 并拉取订阅" >&2
printf '%s\n' "$url" | ssh -- "$push_host" '
  install -m 600 /dev/stdin /var/lib/sing-box-sub/url
  rc=0
  systemctl start sing-box-sub-update.service || rc=$?
  journalctl -u sing-box-sub-update.service -n 5 --no-pager -o cat
  exit "$rc"
'
