---
name: verify-sandbox
description: 验证 nix-config 的 Agent 沙箱（sb、omp-sb、sb sync、launcher、sb.yaml、.sandbox.yaml）行为时使用：在一次性 MSB_HOME 中用当前分支真实构建的 sb 启动主 VM，按功能地图驱动并留存证据，不碰日常 VM
---

# Agent 沙箱真实验证

用户接触的 surface 是宿主 CLI：`omp-sb`、`sb run`、`sb shell`、`sb sync`、`sb status`、`sb up/down/rm`，以及两份配置 `sb.yaml`（能力上限）和项目 `.sandbox.yaml`（能力授权）。机制见 [沙箱 README](../../../modules/features/ai/sandbox/README.md)，用户视角见 [用户指南](../../../docs/user-guide/03-agent-sandbox.md)

先读 [`features/README.md`](features/README.md)，按改动影响选所有对应 feature；一个方便入口通过不代表 map 里其他入口也通过

所有操作经 [`scripts/verify.sh`](scripts/verify.sh)。它把 `SB_CONFIG`（`setup` 时由真实产物的 `.config/sb/config.yaml` 改写，换了内存规格、发布目录与 `msb` 路径）、`MSB_HOME`、`MSB_CONFIG_PATH` 一起指向隔离目录，日常主 VM（`~/Data/sandboxes/msb` 里的 `sb-main`）与宿主 `~/.config/sandbox` 不受影响。并行跑两套时用不同的 `SB_VERIFY_RUN`

## Launch

```bash
V="$(git rev-parse --show-toplevel)/.agents/skills/verify-sandbox/scripts/verify.sh"   # 必须是绝对路径：run 会切到测试项目执行
eval "$($V env)"
$V setup          # 构建当前分支的 Home Manager 产物（主机由 SB_VERIFY_HOST 选）、发布隔离配置、建测试项目
$V doctor
$V sb up          # 首次创建数据卷与主 VM，并自动 sb sync 一次
$V sb status      # 就绪：VM 状态 Running、上限一致 consistent、缺失工具 无
```

- `setup` 需要 Linux 构建器（Native Linux Builder，无需手动启动）
- 宿主 `shared_paths`（默认 `~/Code/kaiyuan`）必须存在，`doctor` 会检查
- 主 VM 规格：`$CPUS` 照抄仓库 `sb.yaml`，`$MEMORY` 为验证用的较小值，用 `SB_VERIFY_MEMORY` 覆盖；其他字段照抄 `sb.yaml`
- 首次 `sb up` 要装插件（`bun install`），耗时取决于网络；mise 工具来自宿主共用层，已装齐时不下载

## Doctor

```bash
$V doctor
```

doctor 任何一项失败即停止，先修前置条件。行为异常时先跑它

## Drive

- 沙箱 CLI：`$V sb <子命令>`，工作目录固定为测试项目 `$HOME/Code/sb-verify-<RUN>`
- guest 内直接检查（绕过上下文，看 VM 本身）：`$V msb exec sb-main -- <命令>`
- 路径：`$V paths`
- 功能步骤见 `features/` 下各文件

## Evidence

```bash
$V run <名字> -- $V sb run uname -m
```

证据写在 `/tmp`，重启后清空，需要长期保留的自行拷走。证明标准：

- 走用户路径（`sb`、`omp-sb`），不手改 guest 内状态冒充结果；`msb exec` 只用于读取旁证
- 同时记录动作与结果状态，例如改 `sb.yaml` 前后各一份 `sb status`
- 验证副作用：共用 mise 目录大小（`du -sk ~/Data/sandboxes/mise/aarch64-linux`）、guest 内文件、宿主 git 提交
- 后台启动的上下文必须保留输出，否则无法区分「没启动」和「行为错误」

## Cleanup

```bash
$V cleanup
```

会清理测试项目对应的 `~/Code/worktrees/<repo>`（`<repo>` 为测试项目名）；证据目录保留在 `/tmp`。不要按进程名 kill：日常主 VM 同样叫 `sb-main`。每次失败的迭代后也执行

## 未覆盖的部分

隔离环境替代了真实 `just hm` 激活，以下步骤在这里不执行，只能在授权的 `just hm` 后观察：

- 激活脚本把配置发布到宿主 `~/.config/sandbox/current`，以及创建共用 mise 目录
- `MSB_HOME`、`MSB_CONFIG_PATH` 由 Home Manager 会话变量注入，需新开终端生效；共用层目录取自 `sb-config.yaml` 的 `mise.host_dir`（来自 `_mise-layer.nix`）
- 日常 `sb-main` 使用 `~/Data/sandboxes/msb`；隔离环境里的 VM 同样叫 `sb-main`，只能靠 `MSB_HOME` 区分

## Gotchas

- `sb sync` 写宿主真实共用 mise 层（设计如此，只补缺）。验证中不要 `mise use -g` 引入新工具再 sync，除非任务需要
- 家里的模型服务在 `$GATEWAY_ADDR`，靠 `sb.yaml` 的 `network.default_grant` 放行；用 IP 直连会因缺 SNI 失败，测试用 `$GATEWAY_URL` 的域名
- Determinate 的 Native Linux Builder 不可用时，`setup` 构建失败。先看 `determinate-nixd version` 的特性列表是否含 `native-linux-builder`，没有就重新 `determinate-nixd auth login`，不改仓库。验证 builder 要真实构建并读产物里的 `uname -m`，不凭 `system-features`，也不用缓存里已有的包
  ```bash
  nix build --no-link --print-out-paths --impure --expr \
    '(builtins.getFlake "nixpkgs").legacyPackages.x86_64-linux.runCommand "probe-${toString builtins.currentTime}" {} "echo hi > $out; uname -m >> $out"'
  ```
