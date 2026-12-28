# ai/co-author

基于 Git 2.54+ 原生 config-based hooks（`[hook "agent-co-authored-by"]`）为 AI agent 的 Git commit 自动追加 `Co-Authored-By` 与 `Generated-By` trailer。

## 契约与边界

- **零插件、零缓存文件**：不依赖 pi/omp 扩展插件，不在磁盘写会话状态缓存，不修改 `core.hooksPath`，与仓库本地 `.git/hooks/prepare-commit-msg` 共存。
- **Git 版本要求**：依赖 Git >= 2.54 的 `[hook "<name>"]` 原生配置。
- **Shell 与进程隔离**：源码 `hook.sh` 保持 POSIX `sh` 兼容，经 Nix `writeShellApplication` 打包后由 `bashNonInteractive` 执行；调用解析器时使用 `python3 -I` 隔离宿主 `PYTHONHOME`/`PYTHONPATH` 等变量，并以 `|| true` 兜底始终 `exit 0`，绝不阻断用户提交。
- **严格触发门控**：严禁仅凭 `OPENAI_MODEL`/`ANTHROPIC_MODEL`/`GEMINI_MODEL` 等通用变量触发，必须命中真实 agent 活动信号：
  - **OMP**（含 `AGENT_HARNESS=omp` 或 `OMPCODE` 非空）：必须同时具备 `PI_SESSION_ID`、`PI_TOOL_CALL_ID` 与可读 `PI_SESSION_FILE`，缺任一项直接跳过（保护 OMP `!` 与 `--no-session`）。
  - **Pi**（含 `AGENT_HARNESS=pi`）：必须同时具备 `PI_SESSION_ID` 与 `PI_MODEL`，缺任一项直接跳过（保护 Pi `!`）。
  - **Claude Code**：`CLAUDECODE` 非空且非 OMP（`OMPCODE` 为空且 `AGENT_HARNESS != "omp"`），并配合 `AGENT_MODEL_NAME`/`AGENT_MODEL`/`ANTHROPIC_MODEL`。
  - **其他显式 harness**：具备 `CODEX_SANDBOX`/`CODEX_THREAD_ID`/`OPENCODE`/`ANTIGRAVITY_CONVERSATION_ID` 或非 omp/pi 的 `AGENT_HARNESS`，并配合显式模型环境变量。

## 探测顺序

1. **Harness**：`AGENT_HARNESS` → `OMPCODE`（`omp`）→ `PI_SESSION_ID`+`PI_MODEL`（`pi`）→ `PI_SESSION_ID`+`PI_TOOL_CALL_ID`（`omp`）→ `CLAUDECODE`（`claude`）→ `CODEX_SANDBOX`/`CODEX_THREAD_ID`（`codex`）→ `OPENCODE`（`opencode`）→ `ANTIGRAVITY_CONVERSATION_ID`（`agy`）。
2. **模型显示名**（显示名优先于模型 ID）：
   - 按当前 harness 读取显式显示名或模型 ID（OMP 主查 `PI_SESSION_FILE`，不会被宿主环境中的 `OPENAI_MODEL` 等劫持）；
   - 读取 `PI_SESSION_FILE` 时，若 `PI_TOOL_CALL_ID` 非空且不以 `prelude-commit-` 开头，从文件尾分块向前以字节子串预过滤并精准匹配 `message.content` 含该 `toolCall`/`tool_use` `id` 的 `assistant` 消息（不因 4 MiB 提前截断），未命中或为 `prelude-commit-*` 时回退到尾部最近一条 `assistant` 或 `model_change`；
   - 目录拆分为 `config_dirs`（`PI_CODING_AGENT_DIR`、`$SB_CONFIG_DIR/.{omp,pi}/agent`、`PI_SESSION_FILE` 对应的 `sessions` 父目录等）与 `data_dirs`（`sessions` 父目录、`$XDG_DATA_HOME/omp`、`PI_CODING_AGENT_DIR` 等），适配沙箱内配置与数据分离；
   - 按 `models.json` → `models.yml` → `models-store.json` → `cache/provider-models/<provider>.json`（仅允许安全 provider 名 `^[A-Za-z0-9._-]+$`）→ `cache/models-registry.json`（支持完整 ID 及去前缀末段匹配，不附加 `(AUTO)`）→ 只读 `models.db`（SQLite `mode=ro`）顺序查找显示名，未命中时回退裸 `model_id`；解析不到模型则直接跳过不写 `unknown`。
3. **版本号**：`AGENT_HARNESS_VERSION` → `<UPPER_HARNESS>_VERSION`（含 `CLAUDE_CODE_VERSION`）→ 跳过 `sec-wrappers`/`shims` 后的真实可执行文件路径与同级 `package.json` → `MISE_DATA_DIR` / `SB_MISE_LAYER` / `XDG_DATA_HOME/mise` 下 `installs` 的 `latest` 软链。无版本时 `Generated-By` 仅写 harness 名，无 harness 时省略 `Generated-By`。
4. **邮箱**：`PI_CO_AUTHORED_BY_EMAIL` → `CO_AUTHORED_BY_EMAIL` → `config_dirs` 下 `config.yml` / `settings.json` 的 `coAuthor.email` → `shelken.dev.ai.coAuthor.email`（默认 `hakase@ooooo.space`）。
5. **去重与清洗**：替换所有 CR/LF 为单空格防 trailer 注入；仅当 `harness == "claude"` 且 commit message 已含 `Co-Authored-By:` 时跳过（OMP 导出兼容 `CLAUDECODE=1` 时不跳过）；通过 `git interpret-trailers` 幂等写入。

## 运行测试

```bash
bash modules/features/ai/co-author/test.sh
```
