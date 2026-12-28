# ai/co-author

基于 Git 2.54+ 原生 config-based hooks（`[hook "agent-co-authored-by"]`），替代 `@shelken/pi-co-authored-by`，为 `omp` 与 `pi` 的 Git commit 自动追加 `Co-Authored-By` 与 `Generated-By` trailer。

## 契约与边界

- **只依赖已核实的原生信号**：不猜测第三方工具的未验证环境变量，不爬内部私有缓存，不硬编码工具目录或 npm 包名表，不碰 `core.hooksPath`，与本地 `.git/hooks` 共存。
- **低开销与安全隔离**：`hook.sh` 纯 shell 门控，人类终端和 `!` 命令零子进程直接 `exit 0`；解析器经 `python3 -I` 隔离运行并以 `|| true` 兜底，异常绝不阻断提交。

## 规则

- **触发条件**：
  - `omp`：`PI_SESSION_ID` + `PI_TOOL_CALL_ID` + 可读 `PI_SESSION_FILE`（跳过 `!` 与 `--no-session`）。
  - `pi`：`PI_SESSION_ID` + `PI_MODEL`（支持 CLI 与未设 `AI_AGENT`/`PI_CODING_AGENT` 的嵌入式 SDK；跳过 `!`）。
- **模型 ID**：
  - `pi`：取 `PI_MODEL`，若带 `PI_PROVIDER/` 前缀则去掉。
  - `omp`：从 `PI_SESSION_FILE` 尾部反向扫描，优先精确匹配 `PI_TOOL_CALL_ID` 对应的 `assistant` 记录，否则回退最近一条 `assistant` / `model_change`；`model_change` 无 `provider` 字段时去掉首个 `/` 前缀（如 `mp/codex/gpt-6.3-astra` → `codex/gpt-6.3-astra`）。
- **版本号**：沿 `PATH` 找同名可执行文件，跳过 `mise` 本体，从 `realpath` 目录段提取纯版本号（如 `19.8.14`、`1.12.0`）；拿不到则 `Generated-By` 只写 harness 名。
- **邮箱**：由 `shelken.dev.ai.coAuthor.email`（默认 `hakase@ooooo.space`）经 `CO_AUTHOR_DEFAULT_EMAIL` 传入。
- **幂等与去重**：消息已有任意 `Co-Authored-By:` 时不再追加第二份；统一经 `git interpret-trailers --in-place --if-exists addIfDifferent` 写入，并对值做空白折叠防换行注入。

## 测试

```bash
bash modules/features/ai/co-author/test.sh
```
