# ai

Agent 相关配置，按能力组织（ADR 0008）。`ai` 是跑 agent 的机器都需要的运行时（沙箱设计见 [sandbox/README.md](./sandbox/README.md)）；只在工作站使用的能力作为独立功能加入 `workstation`

## 新增配置放哪

先问执行节点上跑在沙箱里的 agent 用不用得到：用得到放 `ai` 本体；用不到就新建能力目录，自带 skill（登记到 `shelken.dev.ai.skills`）、命令、cask 和沙箱桩（`shelken.dev.sandbox.hostCommands`），并自行加入角色

## MCP 宿主差异与 `agy` 取舍

各宿主 MCP 声明统一由 [mcp.nix](./mcp.nix) 从 `programs.mcp.servers` 投影，全局 skills 同步目录由 [skill.nix](./skill.nix) 的 `shelken.dev.ai.skillTargets` 控制，各工具的全局 `AGENTS.md` 路径由所属模块登记到 [instructions.nix](./instructions.nix) 的 `shelken.dev.ai.instructionTargets`，自定义 slash commands 由 [commands/default.nix](./commands/default.nix) 分发（`shared/` 同时挂到 `.agents/commands` 与 `.pi/agent/prompts`，`pi/` 仅挂到 `.pi/agent/prompts`）

- `programs.mcp.servers` 的 `timeout` 以毫秒为单位（与 Claude Code、omp 一致），投影到 pi 时换算为秒；各宿主共用该值，只接受未设置或 ≥ 1000（Claude Code 下限 1000，pi 要求 > 0，omp 的 0 表示禁用超时），越界由 `mcp.nix` 的 assertion 拒绝；`enabled = false` 在各宿主一致生效
- 当前启用 `omp-antigravity-bridge`（见 [omp/plugins/package.json](./omp/plugins/package.json)），`omp` 会把 MCP 和 skills 桥接给 `agy`。为避免 `agy` 从 `~/.gemini/config/` 重复挂载，已移除 `mcp.nix` 中的 `agy` MCP 插件投影（不再生成 `~/.gemini/config/plugins/mcp-<name>`），也从 `skillTargets` 默认值移除了 `.gemini/config/skills`
- 该取舍仅在继续使用 `omp-antigravity-bridge` 时成立。若以后停用该插件并改回独立运行 `agy` CLI 或桌面端，需同步恢复 `.gemini/config/skills` 与 `agy` 侧 MCP 挂载
- 恢复独立 `agy` MCP 时注意：`agy` 的 Streamable HTTP `headers` 不展开 `${VAR}` 等系统环境变量，字面量会原样发出。需要凭据的 MCP 须投影为 `~/.gemini/config/plugins/mcp-<name>` 插件并提取 `variables`，部署或轮换凭据后需在 `/plugin` 或桌面端 Plugins 面板手动填入变量并启用插件
