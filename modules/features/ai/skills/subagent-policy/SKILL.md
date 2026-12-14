---
name: subagent-policy
description: 子代理的派发、审查与规划规范，含 `spawn-subagent` 流程。在 Paseo、pi、agy 或 omp 中发起、审查或规划子代理工作时使用。
---

# 子代理

基本规范适用于所有环境。非 Workflow 场景使用下述流程；Workflow 遵循独立编排逻辑。

## 基本规范

- 没有明确理由时，保留子代理已有的 model 和 thinking 配置；确需临时换模型或档位时，使用 `spawn-subagent` 的 `--model` / `--thinking`（或 `batch` manifest 顶层/条目级 `model` / `thinking`）覆盖，不改 `config.yml`
- 小修改不重复派发子代理；只有较大问题或修改才重新审查
- 子代理不再派生子代理；受主代理明确委托执行流程测试或审查协调时，可按主代理身份行事
- 大量变更或多轮任务之后，适合使用 reviewer
- 复审或追问时，Paseo 环境一律用 `spawn-subagent resume <id> -- <新指令>`（或原生 `send_agent_prompt`）；普通终端环境对 pi 用 intercom、对 agy 用 `resume`，主代理有不同意见时可直接讨论直到达成共识
- 派发时提供相关 Issue、背景、前因后果和用户完整意图；细节用查询指针提供，如 Issue 链接和重要文件路径
- 留意用户的说法, 除非用户指定`后缀`或者默认的失败, 当用户说明`task/reviewer`子代理时一般就是默认使用`task/reviewer`的无后缀版本

## `spawn-subagent` 环境限制

- **Paseo 环境**（存在 `PASEO_AGENT_ID`）：优先走 Paseo 原生 `/mcp/agents` 派发，不论对端是 `pi` 还是 `agy`，子代理都挂在父会话 subagent 面板下、无需 `PI_INTERCOM_SESSION_ID`、不走 `intercom`；完成后由 Paseo `notifyOnFinish` 自动唤醒父会话，追问/复审统一用 `spawn-subagent resume <id> -- <新指令>`（或 `send_agent_prompt`）。该模式下工具范围（含 `ro` 与无 `bash`）为 `systemPrompt` 软约束，无工具硬拦截；Pi 自动运行的后台扩展无法靠提示词禁用
- **普通终端环境**（Herdr.app `hc` / 旧 Herdr / Kitty）：
  - 主代理为 `pi`（存在 `PI_INTERCOM_SESSION_ID`）：`spawn-subagent` 派发后立即返回 ID，经 `intercom` 自动注入并唤醒主代理
  - 主代理为 `agy`（无 `PASEO_AGENT_ID` / `PI_INTERCOM_SESSION_ID`，存在 `ANTIGRAVITY_CONVERSATION_ID`）：`spawn` / `batch` / `resume` 保持非阻塞并立即返回 ID，自动以当前会话 ID 维持后台收件箱；派发或 `resume` 后在后台运行 `spawn-subagent wait`（可带 `--count N`）并结束当前回合，待子代理回传使 `wait` 退出后自动唤醒主会话
  - Oh My Pi（omp）使用原生子代理控制，只有 agy profile（如 `reviewer-agy`、`task-agy`）在 omp 中也用 `spawn-subagent` 派发
  - agy profile 启动交互式 agy CLI：子代理自己不调用工具回传；agy 没有 intercom 工具，主代理不能向它发 intercom 消息，追加任务一律用 `resume`
  - hc 可能把运行中的 agy 子终端误报为 `blocked (auth)`，以 intercom 回传或 `hc read` 的画面为准
- `scout` 在 pi 中只靠提示词约束输出结构（omp 里由 output schema 强制）；需要稳定的 Summary/Files/Architecture 三段式时，在派发任务里明确要求格式

## `spawn-subagent` 流程

**第一步：运行 `spawn-subagent -h`**。命令语法、覆盖参数、`--dry-run`、单发/batch/resume/close/ps 用法、后端优先级、失败分类、manifest 格式、profile 机制、退出码，全部以 `-h` 为准，不在此记录（可能过时）。

然后按 SOP：

1. `spawn-subagent list` 查看可用 profile、对应 `RUNNER`（`pi` / `agy`）、权限与默认 `MODEL`/`THINK`；覆盖不确定的型号/档位时可先加 `--dry-run` 预检
2. 派发成功后主代理**立即结束当前回合**（不再调用任何工具、不 sleep、不轮询）：Paseo 环境由 `notifyOnFinish` 自动注入结论并唤醒主代理；普通终端下 `pi` 主代理经 `intercom` 自动唤醒，`agy` 主代理在后台启动 `spawn-subagent wait` 后立即结束当前回合。这是唯一可靠做法，不用 `hc wait` 或轮询代替
3. 结论收齐后按需 `spawn-subagent close <id>`（或 `close --finished` / `--all`）清理（Paseo 执行归档，hc 执行 `kill` + `rm`）
   - 任务执行中子代理 blocked / failed：保留供用户检查，不自动关闭
   - 派发阶段健康门或启动校验失败：脚本自动清理不残留（详见 `-h`）
