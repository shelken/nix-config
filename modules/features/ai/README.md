# ai

Agent 相关配置，按能力组织（ADR 0008）。`ai` 是跑 agent 的机器都需要的运行时（沙箱设计见 [sandbox/README.md](./sandbox/README.md)）；只在工作站使用的能力作为独立功能加入 `workstation`

## 新增配置放哪

先问执行节点上跑在沙箱里的 agent 用不用得到：用得到放 `ai` 本体；用不到就新建能力目录，自带 skill（登记到 `shelken.dev.ai.skills`）、命令、cask 和沙箱桩（`shelken.dev.sandbox.hostCommands`），并自行加入角色

## MCP 宿主差异

各宿主 MCP 声明统一由 [mcp.nix](./mcp.nix) 从 `programs.mcp.servers` 投影

- Antigravity（`agy`）的 Streamable HTTP `headers` 不展开 `${VAR}` 等系统环境变量，所有字面量会原样发出。因此需要凭据的 MCP 在 `agy` 侧投影为 `~/.gemini/config/plugins/mcp-<name>` 插件并从 `headers` 自动提取 `variables`，首次部署或轮换凭据后需在 `/plugin` 或桌面端 Plugins 面板手动填入对应变量并启用插件
