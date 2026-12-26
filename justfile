set positional-arguments := true
set dotenv-load := true
set dotenv-filename := ".host-profile"

profile := "$PROFILE"
local_secrets_dir := env_var_or_default("LOCAL_SECRETS_DIR", home_dir() + "/Code/active/secrets.nix")

alias b := rebuild
alias bd := rebuild-debug
alias sw := switch
[macos]
alias hmb := hm-build

# 显式帮助
default:
    @just --list

# git add all
[group('git')]
add:
    @git add .

# 构建前摘要：要真编译什么、要下载多少；kind 为 system（默认）、home、deploy
[group('build')]
plan host=profile kind="system":
    @utils/script/just/nix_plan.py {{ host }} {{ kind }}

# nixos deploy
[group('build')]
[linux]
deploy host mach:
    @nixos-rebuild switch --flake .#{{ host }} --target-host {{ mach }} --use-remote-sudo --verbose

# 默认 --skip-checks: deploy-rs 的 check 阶段会对整个 flake 跑 nix flake check,
# 求值所有主机（含 linux 的 IFD/assertion 问题），与目标节点无关也会失败。
[doc('远程部署受管主机，支持自动/手动指定构建机与首次接管，用法: just deploy <主机> [--builder <构建机>] [--bootstrap <ip>] [--dry-activate ...]')]
[group('build')]
[macos]
deploy host *args:
    @{{ justfile_directory() }}/utils/script/just/deploy-host.sh "$@"

[doc('生成 UEFI VM 或 HK1 救援镜像，用法: just gen-image [x86_64|aarch64|hk1box-usb] [--builder <构建机>] [--compress] [--dry-run]')]
[group('build')]
gen-image *args:
    @{{ justfile_directory() }}/utils/script/just/gen-image.sh "$@"

[doc('各主机部署当前工作区后会变什么（只求值不构建），用法: just deploy-diff [主机...]')]
[group('build')]
deploy-diff *hosts:
    @{{ justfile_directory() }}/utils/script/just/deploy_diff.py {{ hosts }}

[doc('先 deploy-diff（默认跳过 comin 节点，加 --keep 保留），确认后并发部署免交互主机并同步预热交互主机、逐台激活、滚动部署 k3s，用法: just deploy-all [--keep] [主机...]')]
[group('build')]
[macos]
deploy-all *args:
    @{{ justfile_directory() }}/utils/script/just/deploy_diff.py --deploy "$@"

# 格式化
[group('flake')]
fmt:
    @deadnix -e
    @nix fmt .

# 清理无用的包
[group('gc')]
gc duration="1d":
    @sudo nix profile wipe-history --older-than {{ duration }} --profile /nix/var/nix/profiles/system
    @nix profile wipe-history --older-than {{ duration }} --profile ~/.local/state/nix/profiles/home-manager
    @nix store gc

# 不加 --keep-one 会把 direnv gcroot 一并清掉，devshell 每次进项目都要重新构建
# 清理所有(系统/项目)，每个 direnv 项目保留一个 gcroot
[group('gc')]
gc-all:
    @nh clean all -a --keep-one
    @nix store gc

# 显示历史配置列表
[group('build')]
[macos]
ls-gen:
    @sudo darwin-rebuild --list-generations

# hash 计算统一入口（见 utils/script/just/prefetch.sh --help）
[group('flake')]
prefetch *args:
    @{{ justfile_directory() }}/utils/script/just/prefetch.sh {{ args }}

# 拉取并变基，有本地改动时自动暂存再恢复
[group('git')]
pull:
    @git pull --rebase --autostash

# nixos 重建
[group('build')]
[linux]
rebuild host=profile:
    nh os build -H {{ host }} .

# mac 构建; host 对应当前主机名
[group('build')]
[macos]
rebuild host=profile:
    nh darwin build -H {{ host }} . --extra-experimental-features "nix-command flakes"

# nixos 重建(调试)
[group('build')]
[linux]
rebuild-debug host=profile:
    nh os build -H {{ host }} . -v

# 构建; 调试
[group('build')]
[macos]
rebuild-debug *args:
    nh darwin build -H {{ profile }} . -v -- {{ args }}

# 交互式源码查看
[group('flake')]
[macos]
repl host=profile:
    @nix repl .#darwinConfigurations.{{ host }}

# 交互式源码查看
[group('flake')]
[linux]
repl host=profile:
    @nix repl .#nixosConfigurations.{{ host }}

# 回滚配置
[group('build')]
[macos]
rollback:
    @sudo darwin-rebuild --rollback

# 搜索包
[group('flake')]
search pkg num='10':
    @nh search -l {{ num }} -c nixos-unstable {{ pkg }}

# nixos 重建
[group('build')]
[linux]
switch host=profile:
    @nh os switch -H {{ host }} .

# 应用配置; target对应当前主机名
[group('build')]
[macos]
switch *args: rebuild-debug
    nh darwin switch -H {{ profile }} . -- {{ args }}

# 仅构建 Home Manager（查看差异，不应用）
[group('build')]
[macos]
hm-build *args:
    nh home build -c {{ profile }} . -v -- {{ args }}

# 仅应用 Home Manager
[group('build')]
[macos]
hm *args:
    nh home switch -c {{ profile }} . -- {{ args }}

# 推送经原生派生属性过滤的本机编译产物到内网 niks3 缓存（不推整系统闭包、不创建 pin，离线快速失败）
[group('build')]
[macos]
cache-push target="/run/current-system":
    #!/usr/bin/env bash
    set -euo pipefail
    url="${NIKS3_SERVER_URL:-https://niks3.int.ooooo.space}"
    curl -fsS -m 2 "$url/health" >/dev/null || { echo "cache-push: niks3 不可达（不在内网？），中止" >&2; exit 1; }
    info=$(nix path-info --json --json-format 2 --recursive "{{ target }}")
    ult_paths=$(jq -r '.info | to_entries[] | select(.value.ultimate and .value.deriver) | "/nix/store/" + .key' <<< "$info" | LC_ALL=C sort -u)
    drvs=()
    while IFS= read -r d; do [ -f "$d" ] && drvs+=("$d"); done < <(
        jq -r '.info | to_entries[] | select(.value.ultimate and .value.deriver) | "/nix/store/" + .value.deriver' <<< "$info" | LC_ALL=C sort -u
    )
    (( ${#drvs[@]} )) || { echo "cache-push: 无需要上传的本机编译产物"; exit 0; }
    paths=()
    while IFS= read -r p; do [ -n "$p" ] && paths+=("$p"); done < <(
        LC_ALL=C comm -12 <(printf '%s\n' "$ult_paths") <(
            printf '%s\n' "${drvs[@]}" | xargs -n 100 nix derivation show \
            | jq -r '
                (.derivations // .) | to_entries[] | .value |
                ((.env // {}) + (.structuredAttrs // {})) as $a |
                select(
                  ($a.allowSubstitutes | . != false and . != "" and . != "0") and
                  ($a.preferLocalBuild | . != true and . != "1") and
                  (($a.outputHash // "") == "") and
                  (($a.buildCommand // "") == "")
                ) |
                .outputs[].path // empty | if startswith("/nix/store/") then . else "/nix/store/" + . end
              ' | LC_ALL=C sort -u
        )
    )
    (( ${#paths[@]} )) || { echo "cache-push: 无需要上传的本机编译产物"; exit 0; }
    printf 'cache-push: 上传 %d 个路径:\n' "${#paths[@]}"
    printf '  %s\n' "${paths[@]}"
    niks3 push --server-url "$url" "${paths[@]}"

# 本地联动调试构建：直接挂载本地 secrets.nix，无需等待 push 到 GitHub 和 upp
[group('build')]
[macos]
hm-dev-build *args:
    nh home build -c {{ profile }} . -v -- --override-input secrets path:{{ local_secrets_dir }} {{ args }}

# 本地联动快速应用：直接挂载本地 secrets.nix 应用配置，秒级生效
[group('build')]
[macos]
hm-dev *args:
    nh home switch -c {{ profile }} . -v -- --override-input secrets path:{{ local_secrets_dir }} {{ args }}

# 在真实 just hm 运行时逐项打印激活耗时（会应用配置，不改任何 Nix 配置）
[group('build')]
[macos]
hm-timing *args:
    @{{ justfile_directory() }}/utils/script/just/hm-timing.sh "$@"

# 并行求值所有主机并禁用 IFD；读私有 secrets 失败等非 IFD 错误只给 warning
[group('flake')]
check-ifd *args:
    @{{ justfile_directory() }}/utils/script/just/check_ifd.py {{ args }}

# 更新非底包输入（排除 nixpkgs 与 nixpkgs-darwin；底包请用 just up-check）
[group('flake')]
up:
    @{{ justfile_directory() }}/utils/script/just/up_check.py --others

[doc('按编译依赖下载量与总下载量对比 nixpkgs 发布点，--apply [input|hash] 写入并更新其余输入')]
[group('flake')]
up-check *args:
    @{{ justfile_directory() }}/utils/script/just/up_check.py "$@"

# 列出没有被任何主机载入的功能模块文件（仅统计 git 已跟踪的 modules/features、modules/profiles）
[group('flake')]
unused:
    @{{ justfile_directory() }}/utils/script/just/unused_modules.py

# 指定输入更新
[group('flake')]
upp input:
    @nix flake update {{ input }}

# view flake.lock
[group('flake')]
view:
    @nix-melt

# 装机与演练：kexec-cache、Lima 演练机（just anywhere::<配方>）
[group('modules')]
mod anywhere 'just/anywhere.just'

# macOS 专用（just mac::<配方>）
[group('modules')]
[macos]
mod mac 'just/mac.just'

# Linux 专用：qip、wipe（just linux::<配方>）
[group('modules')]
[linux]
mod linux 'just/linux.just'

# AI 工具链同步（just ai::mp-sync / just ai::pi-compaction）
[group('modules')]
mod ai 'just/ai.just'

# DNS 配置：编辑加密的 dnsconfig（just dns::edit）
[group('modules')]
mod dns 'just/dns.just'

# OpenWrt 路由器：导入现状、看差异、下发（just router::<配方>）
[group('modules')]
mod router 'just/router.just'

# k3s 节点：逐台滚动部署（just k8s::deploy [节点...]）
[group('modules')]
mod k8s 'just/k8s.just'
