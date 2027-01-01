---
name: subagent-policy
description: 子代理的派发、审查与规划规范，含 `spawn-subagent` 流程。在 Paseo、pi、agy 或 omp 中发起、审查或规划子代理工作时使用。
---

# 子代理

基本规范适用于所有环境。非 Workflow 场景使用下述流程，Workflow 遵循独立编排逻辑

## 当前使用习惯(2027-01-01)

**按优先级来,出错才切换次优先级模型,要换模型应该先询问用户是否可以切换**

- 调查任务可以派发子代理 `scout`;  用scout操作时 优先派发 `mp/raccoon` 对应的`deepseek-v4-1-flash-1214:high`模型; 其次是派发`gemini-helium:high`; 严谨的任务调查可以考虑 `task-gpt`
- reviewer时默认用`reviewer-gpt`; 其次是`reviewer-gemini`
- 普通简单任务 `gemini-helium:high` 直接完成
- 需要复杂代码工作的 用 `gemini-4-neon:high`
- `需要精准信息核查|事实核查`用`reviewer-gpt`等GPT家族
- 文档工作(润色和面向用户等)使用`gemini-helium:medium`(ds或gemini家族)完成
- 禁止使用GPT家族的模型来参与代码设计,文档编辑工作
- 当前不可用有: claude相关模型
- 方案设计后 如果要审核方案 使用`advisor`审核方案; 尽量使用和当前非同型号模型; 当前advisor仅用`astra/carbon/opus/fable`级别的模型; 没有特别情况用默认无须指定; 遇到疑难问题, 在请教advisor给思路或者排查时可以让其留下, 方便复用

## 基本规范

- 没有明确理由时保留子代理已有的 model 与 thinking；确需临时覆盖时用 `spawn-subagent` 的 `--model` / `--thinking` 或 `batch` manifest 覆盖，不改 `config.yml`
- 小修改不重复派发子代理，较大变更或多轮任务后再启用 reviewer
- 子代理不再派生子代理；受主代理明确委托执行流程测试或审查协调时可按主代理身份行事
- 复审或追问时，Paseo 环境统一用 `spawn-subagent resume <id> -- <新指令>`（或原生 `send_agent_prompt`）；普通终端环境对 `pi` 可用 `intercom` 或 `resume`，对 `agy` 统一用 `resume`，主代理有不同意见可直接讨论至共识
- 派发时提供 Issue、背景、前因后果与用户完整意图；细节给查询指针（Issue 链接与关键文件路径）
- 除非用户指定后缀或默认 profile 失败，提到 `task` / `reviewer` 时默认使用无后缀版本

## 环境说明

- **Paseo**（存在 `PASEO_AGENT_ID`）：走 Paseo 原生 `/mcp/agents` 派发，不依赖 `PI_INTERCOM_SESSION_ID`，完成后由 `notifyOnFinish` 自动唤醒；工具范围（`ro` 与无 `bash`）为 `systemPrompt` 软约束，Pi 自动触发的后台扩展无法靠提示词禁用
- **普通终端**（Herdr.app `hc` / 旧 Herdr / Tern / Kitty）：
  - `pi` 主代理（存在 `PI_INTERCOM_SESSION_ID`）：派发与 `resume` 立即返回 ID，经 `intercom` 自动唤醒
  - `agy` 主代理（无 `PASEO_AGENT_ID` 与 `PI_INTERCOM_SESSION_ID`，存在 `ANTIGRAVITY_CONVERSATION_ID`）：派发与 `resume` 保持非阻塞返回 ID，后台运行 `spawn-subagent wait`（可带 `--count N`）并结束当前回合，收到回传后 `wait` 退出唤醒主会话
  - `omp` 使用原生子代理控制，仅 `agy` profile（如 `reviewer-agy`、`task-agy`、`scout-agy`）走 `spawn-subagent`
  - `agy` 子代理启动交互式 CLI，由 Stop hook 自动回传，不具备 `intercom` 工具；追加任务统一用 `resume`
  - `hc` 可能把运行中的 `agy` 子终端误报为 `blocked (auth)`，以回传结论或 `hc read` 画面为准
- `scout` 在 `pi` 中靠提示词约束输出结构，需要 Summary / Files / Architecture 三段式时在任务中明确要求

## 派发流程

**第一步：运行 `spawn-subagent -h`**。语法、参数覆盖、`--dry-run`、manifest 格式、单发 / `batch` / `wait` / `resume` / `ps` / `close`、后端优先级、失败分类与退出码均以 `-h` 为准

1. 运行 `spawn-subagent list` 查看可用 profile、`RUNNER`、权限与默认 `MODEL`/`THINK`；覆盖不确定的型号或档位时先加 `--dry-run` 预检
2. 派发成功后主代理**立即结束当前回合**（不再调用其他工具、不 sleep、不轮询）：Paseo 等 `notifyOnFinish` 唤醒；普通终端中 `pi` 等 `intercom` 唤醒，`agy` 在后台启动 `spawn-subagent wait` 后立即结束回合
3. 结论收齐后按需执行 `spawn-subagent close <id>`（或 `close --all`，Paseo、`hc` 与 Tern 另支持 `close --finished`）清理
   - 任务执行中子代理 blocked 或 failed：保留供用户检查，不自动关闭
   - 派发阶段启动校验或健康门失败：脚本自动清理不残留
