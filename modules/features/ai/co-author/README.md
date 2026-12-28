# ai/co-author

基于 Git 2.54+ 原生 config-based hooks（`[hook "agent-co-authored-by"]`）为 AI agent 提交自动写入 `Co-Authored-By` 与 `Generated-By` trailer

## 功能

- 宿主与沙箱共用原生 `[hook "agent-co-authored-by"]`，不修改 `core.hooksPath`，与本地 `.git/hooks` 共存
- 仅对正常新提交与 amend 署名，跳过 `rebase` 与 `cherry-pick` 重放提交，保留 Git 对空消息与纯注释消息的拒绝行为
- 人类普通提交、独立 `!` 命令与 OMP/Pi CLI `--no-session` 跳过；嵌套 Pi 的 `!` 会继承父进程 `PI_*` 变量，hook 层无法与外层 Pi bash 区分（已知边界）
- 遇到 OMP 与 Pi 信号冲突时跳过，避免误签；`omp-antigravity-bridge` 直连 `AGY_BIN` 且无 `PI_TOOL_CALL_ID` 时按 `ANTIGRAVITY_*` 识别为 `agy`
- 解析进程通过 `python3 -I` 隔离并以 `|| true` 兜底，异常不阻断提交
- `Co-Authored-By` 使用模型 ID（三段式或带 provider 前缀时去掉首段保留二级），拿不到模型直接跳过
- `Generated-By` 对 `agy` 优先读 `ANTIGRAVITY_LS_VERSION`，其余沿 `PATH` 跳过 `mise` 本体取 `realpath` 版本段，取不到时仅写 harness 名
- 经 `git interpret-trailers --no-divider` 解析 trailer 块，已有 `Co-Authored-By:` 时跳过追加
- hook 命令绑定 Nix store 绝对路径，非登录或极简 `PATH` 环境下同样可运行
- 通过 `shelken.dev.ai.coAuthor.email` 统一配置默认邮箱

## 各 harness 变量来源

- `omp`：子进程环境变量 `OMPCODE`、`PI_SESSION_ID`、`PI_TOOL_CALL_ID` 与 `PI_SESSION_FILE`（会话 `.jsonl` 末尾反向匹配 `toolCall` 或回退最近记录取模型 ID，无原生模型与版本变量，见 `cli.js` 与 `pi-natives/native/index.d.ts`）
- `pi`：子进程环境变量 `AI_AGENT`、`PI_CODING_AGENT`、`PI_SESSION_ID`、`PI_PROVIDER`、`PI_MODEL` 与 `PI_SESSION_FILE`（CLI/RPC 缺失 `PI_SESSION_FILE` 视为 `--no-session` 跳过；嵌入式 SDK 无 CLI 标记时凭 `PI_SESSION_ID` 与 `PI_MODEL` 识别，见 `docs/environment-variables.md` 与 `dist/core/tools/bash.js`）
- `codex`：子进程注入 `CODEX_THREAD_ID`、`CODEX_SANDBOX`（网络受限时含 `CODEX_SANDBOX_NETWORK_DISABLED`），不导出模型与版本变量（未接入）
- `claude`：本机二进制含 `CLAUDECODE`，不导出模型与版本给 Bash 子进程且自身会写署名（未接入）
- `agy`：子进程环境变量 `ANTIGRAVITY_AGENT`、`ANTIGRAVITY_APP_DATA_DIR`、`ANTIGRAVITY_CONVERSATION_ID` 与 `ANTIGRAVITY_LS_VERSION`（直接读 `<ANTIGRAVITY_APP_DATA_DIR>/brain/<ANTIGRAVITY_CONVERSATION_ID>/.system_generated/logs/transcript.jsonl` 末尾最新 `PLANNER_RESPONSE.model`，无原生模型变量）
- `opencode`：上游设置 `OPENCODE_SESSION_ID`，未确认导出模型与版本变量（未接入）

## 实现与测试

- 模块与配置见 `default.nix`、`_package.nix`、`hook.sh`、`co_author.py`
- 沙箱接入见 `../sandbox/_guest.nix` 与 `../../dev/git/default.nix`
- 运行集成测试
  ```bash
  bash modules/features/ai/co-author/test.sh
  ```
