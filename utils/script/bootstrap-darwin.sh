#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

DRY_RUN=0
HOST=""

usage() {
  cat <<'EOF'
用法: ./utils/script/bootstrap-darwin.sh <主机> [--dry-run]

以 1Password (op) 为唯一手动认证入口，完成 macOS 单机首次初始化与切换。

选项:
  --dry-run   只执行校验与只读探测，不写文件、不构建、不激活
  -h, --help  显示帮助
EOF
}

die() {
  printf '错误: %s\n' "$*" >&2
  exit 1
}

log() {
  printf '==> %s\n' "$*"
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -*)
        die "未知选项: $1（运行 --help 查看用法）"
        ;;
      *)
        [[ -z "$HOST" ]] || die "只能指定一个主机名，多余参数: $1"
        HOST="$1"
        shift
        ;;
    esac
  done

  [[ -n "$HOST" ]] || {
    usage >&2
    exit 2
  }
}

ensure_environment() {
  [[ "$(uname -s)" == "Darwin" ]] || die "本脚本仅用于 macOS (Darwin)"
  [[ "$(id -u)" -ne 0 ]] || die "请用普通用户运行，切勿整条脚本加 sudo"

  if ! command -v brew >/dev/null 2>&1; then
    if [[ -x /opt/homebrew/bin/brew ]]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [[ -x /usr/local/bin/brew ]]; then
      eval "$(/usr/local/bin/brew shellenv)"
    else
      die "未找到 Homebrew，请先安装 Homebrew"
    fi
  fi

  if ! command -v nix >/dev/null 2>&1; then
    if [[ -f /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ]]; then
      # EXTERNAL: Determinate Nix 安装后需显式加载 profile 脚本才能在当前 shell 使用 nix
      set +u
      source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
      set -u
    else
      die "未找到 Nix，请先安装 Determinate Nix"
    fi
  fi

  cd "$REPO_ROOT"

  local expected_user current_user host_type
  expected_user="$(nix eval --file vars/default.nix --raw --apply 'f: (f { lib.toSentenceCase = x: x; }).username')"
  current_user="$(id -un)"
  [[ "$current_user" == "$expected_user" ]] || die "当前用户名 (${current_user}) 与 vars/default.nix 的 username (${expected_user}) 不一致"

  host_type="$(nix eval --file hosts/default.nix --raw --apply "h: if builtins.hasAttr \"${HOST}\" h then h.\"${HOST}\".type else \"\"" 2>/dev/null || true)"
  [[ "$host_type" == "darwin" ]] || die "主机 '${HOST}' 未在 hosts/default.nix 登记为 darwin 主机"
}

ensure_op_cli() {
  if command -v op >/dev/null 2>&1; then
    return
  fi

  log "本机未安装 op，通过 Nix 临时获取 1Password CLI"
  local op_store
  # EXTERNAL: nixpkgs 中的 _1password-cli 标记为 unfree，引导期尚未接管系统 nix.conf，需带 --impure 与 NIXPKGS_ALLOW_UNFREE=1
  op_store="$(NIXPKGS_ALLOW_UNFREE=1 nix build --impure --no-link --print-out-paths \
    --extra-experimental-features 'nix-command flakes' \
    'github:nixos/nixpkgs/nixpkgs-unstable#_1password-cli')"
  export PATH="${op_store}/bin:${PATH}"
}

ensure_op_session() {
  unset OP_SERVICE_ACCOUNT_TOKEN

  if op whoami >/dev/null 2>&1; then
    return
  fi

  log "登录 1Password"
  local raw_accounts
  raw_accounts="$(op account list --format=json 2>/dev/null || echo '[]')"
  if [[ "$raw_accounts" == "[]" || -z "$raw_accounts" ]]; then
    op account add
  fi

  eval "$(op signin)"
  op whoami >/dev/null 2>&1 || die "1Password 登录验证失败"
}

with_github_token() {
  # EXTERNAL: Nix 拉取 git+https flake 输入时调用系统 git 并透传 GIT_CONFIG_*；用一次性内存 credential helper 避免把 PAT 写进 URL 日志或 ~/.gitconfig
  BOOTSTRAP_GH_TOKEN="$GH_TOKEN" \
  GIT_CONFIG_COUNT=2 \
  GIT_CONFIG_KEY_0="credential.https://github.com.helper" \
  GIT_CONFIG_VALUE_0="" \
  GIT_CONFIG_KEY_1="credential.https://github.com.helper" \
  GIT_CONFIG_VALUE_1='!f() { [ "$1" = get ] && printf "username=x-access-token\npassword=%s\n" "$BOOTSTRAP_GH_TOKEN"; }; f' \
    "$@"
}

provision_age_key() {
  local ref="op://Secrets/age-${HOST}/credential"
  local target="${HOME}/.config/sops/age/keys.txt"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    op read "$ref" >/dev/null || die "无法读取 ${ref}"
    log "[dry-run] 已验证可读取 ${ref} -> ${target}"
    return
  fi

  if [[ -s "$target" ]]; then
    log "已存在 ${target}，跳过拉取 age 私钥"
    return
  fi

  log "从 1Password 拉取 age 私钥至 ${target}"
  mkdir -p "${HOME}/.config/sops/age"
  chmod 700 "${HOME}/.config/sops/age"
  op read --out-file "$target" --file-mode 0600 "$ref"
}

provision_ssh_key() {
  local priv_ref="op://Secrets/ssh-ooooo/private_key?ssh-format=openssh"
  local pub_ref="op://Secrets/ssh-ooooo/public_key"
  local priv_target="${HOME}/.ssh/id_ed25519"
  local pub_target="${HOME}/.ssh/id_ed25519.pub"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    op read "$priv_ref" >/dev/null || die "无法读取 ${priv_ref}"
    op read "$pub_ref" >/dev/null || die "无法读取 ${pub_ref}"
    log "[dry-run] 已验证可读取 ssh-ooooo -> ${priv_target}"
    return
  fi

  if [[ -s "$priv_target" ]]; then
    log "已存在 ${priv_target}，跳过拉取 SSH 私钥"
    return
  fi

  log "从 1Password 拉取工作站主 SSH 密钥 ssh-ooooo 至 ${priv_target}"
  mkdir -p "${HOME}/.ssh"
  chmod 700 "${HOME}/.ssh"

  local tmp_priv
  tmp_priv="$(mktemp "${HOME}/.ssh/.id_ed25519.XXXXXX")"
  trap 'rm -f "$tmp_priv"' RETURN
  op read --force --out-file "$tmp_priv" --file-mode 0600 "$priv_ref"

  log "请为落盘的本地 SSH 私钥设置强口令"
  ssh-keygen -p -P "" -f "$tmp_priv" || die "设置 SSH 私钥口令失败，已清理临时文件"
  if ssh-keygen -y -P "" -f "$tmp_priv" >/dev/null 2>&1; then
    die "SSH 私钥口令不能为空，已清理临时文件"
  fi

  mv "$tmp_priv" "$priv_target"
  chmod 600 "$priv_target"
  op read --force --out-file "$pub_target" --file-mode 0644 "$pub_ref"
}

main() {
  parse_args "$@"
  ensure_environment
  ensure_op_cli
  ensure_op_session

  log "读取用于拉取私有 secrets.nix 的只读 GitHub PAT"
  GH_TOKEN="$(op read 'op://Secrets/nix-secrets-ro/credential')"
  [[ -n "$GH_TOKEN" ]] || die "从 op://Secrets/nix-secrets-ro/credential 读取到的 PAT 为空"

  log "探测主机 ${HOST} 的 secrets 与工作站角色配置"
  local secrets_enabled is_workstation
  secrets_enabled="$(with_github_token nix eval --json \
    --extra-experimental-features 'nix-command flakes' \
    ".#darwinConfigurations.${HOST}.config.shelken.secrets.enable")"
  is_workstation="$(with_github_token nix eval --json \
    --extra-experimental-features 'nix-command flakes' \
    ".#darwinConfigurations.${HOST}.config.homebrew.casks" \
    --apply 'c: builtins.any (x: (x.name or x) == "1password") c')"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "[dry-run] 主机 ${HOST} 的 shelken.secrets.enable = ${secrets_enabled}，workstation = ${is_workstation}"
  else
    log "写入 .host-profile (PROFILE=${HOST})"
    printf 'PROFILE=%s\n' "$HOST" > "${REPO_ROOT}/.host-profile"
  fi

  if [[ "$secrets_enabled" == "true" ]]; then
    provision_age_key
  else
    log "主机 ${HOST} 未启用 shelken.secrets.enable，跳过 age 私钥"
  fi

  if [[ "$is_workstation" == "true" ]]; then
    provision_ssh_key
  else
    log "主机 ${HOST} 非工作站，跳过拉取主 SSH 私钥"
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "[dry-run] 全部前置校验通过，未修改任何文件"
    return
  fi

  log "以普通用户构建 darwinConfigurations.${HOST}.system"
  local system_out
  system_out="$(with_github_token nix build --no-link --print-out-paths \
    --extra-experimental-features 'nix-command flakes' \
    ".#darwinConfigurations.${HOST}.system")"

  log "激活系统配置（需要 sudo）"
  # EXTERNAL: darwin-rebuild switch 会以 root 重新执行 nix build 导致丢失普通用户临时 git 凭据；直接设置 system profile 并运行 activate 等价于 switch 且不二次构建
  sudo nix-env -p /nix/var/nix/profiles/system --set "$system_out"
  sudo "${system_out}/activate"

  log "初始化完成！请打开新 shell 后使用 just sw 进行日常切换"
}

main "$@"
