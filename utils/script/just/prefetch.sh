#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
用法: prefetch <子命令> [参数]

  gh <owner/repo|url> [rev]     GitHub 仓库 → pkgs.fetchFromGitHub 代码块
                                rev 省略或传 HEAD 时取默认分支最新提交
  git <url> <rev> [--submodules] git 任意来源 → pkgs.fetchgit 代码块
  url <url> [--unpack]          普通文件 → hash;--unpack 用于解包后的目录树
  sha256 <url>                  下载文件的裸 sha256(base16),用于非 nix 场景
EOF
}

nar_hash() {
  local json
  json=$(prefetch_json "$1") || return 1
  jq -r '.hash' <<<"$json"
}

prefetch_json() {
  local ref=$1 out err
  err=$(mktemp)
  if ! out=$(nix flake prefetch --json "$ref" 2>"$err"); then
    echo "prefetch 失败: $ref" >&2
    cat "$err" >&2
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  printf '%s\n' "$out"
}

fmt_date() {
  date -r "$1" +%F 2>/dev/null || date -d "@$1" +%F 2>/dev/null || echo "$1"
}

cmd_gh() {
  local input=${1:?owner/repo 或 url 必填}
  local rev=${2:-HEAD}
  local owner repo

  input=${input#https://github.com/}
  input=${input#git@github.com:}
  input=${input%.git}
  owner=${input%%/*}
  repo=${input#*/}

  local ref="github:$owner/$repo"
  [[ $rev != HEAD ]] && ref="$ref/$rev"

  local json hash full_rev date
  json=$(prefetch_json "$ref") || return 1
  hash=$(jq -r '.hash' <<<"$json")
  full_rev=$(jq -r '.locked.rev' <<<"$json")
  date=$(jq -r '.locked.lastModified' <<<"$json")

  cat <<EOF
# $owner/$repo @ $full_rev ($(fmt_date "$date"))
pkgs.fetchFromGitHub {
  owner = "$owner";
  repo  = "$repo";
  rev   = "$full_rev";
  hash  = "$hash";
};
EOF
}

cmd_git() {
  local url=${1:?url 必填}
  local rev=${2:?rev 必填}
  shift 2
  local submodules=false
  for a in "$@"; do [[ $a == --submodules ]] && submodules=true; done

  local ref="git+$url?rev=$rev&shallow=1"
  [[ $submodules == true ]] && ref="$ref&submodules=1"

  local hash
  hash=$(nar_hash "$ref") || return 1

  cat <<EOF
pkgs.fetchgit {
  url   = "$url";
  rev   = "$rev";
  hash  = "$hash";
};
EOF
}

cmd_url() {
  local url=${1:?url 必填}
  local unpack=false
  [[ ${2:-} == --unpack ]] && unpack=true

  local args=(--type sha256 "$url")
  [[ $unpack == true ]] && args=(--unpack "${args[@]}")

  local raw
  if ! raw=$(nix-prefetch-url "${args[@]}" 2>&1 | tail -1); then
    echo "prefetch 失败: $url" >&2
    echo "$raw" >&2
    return 1
  fi
  nix hash convert --to sri --hash-algo sha256 "$raw"
}

cmd_sha256() {
  local url=${1:?url 必填}
  curl -fsSL "$url" | shasum -a 256 | cut -d' ' -f1
}

case ${1:-} in
gh) shift; cmd_gh "$@" ;;
git) shift; cmd_git "$@" ;;
url) shift; cmd_url "$@" ;;
sha256) shift; cmd_sha256 "$@" ;;
-h | --help | help | '') usage ;;
*)
  echo "未知子命令: $1" >&2
  usage >&2
  exit 1
  ;;
esac
