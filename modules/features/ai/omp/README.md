# omp

- `/export`：在 Web 页面查看完整上下文；`/hub`：查看 subagent 活动状态
- `plugins/install.sh` 将 `plugins/package.json` 拷入运行目录安装，避免写穿仓库工作树
- `models.yml` 的 `apiKey` 填环境变量名：OMP 的 `resolveConfigValue` 先查环境变量，查不到才当字面量

## Compaction 与 `omp-antigravity-bridge`

- [config.yml](./config.yml) 关闭 `experimentalContextManagement`（回落默认 `false`）并移除自定义 `methodOrder`，兼容 `omp-antigravity-bridge`：实验性 `experimental-context-rollover` 生成的 `<context-window-rollover>` 前缀不被桥接识别为 compaction summary，依赖的 `new_context` 也被桥接屏蔽，且每次冷恢复触发都会发 `session_compact` 强制新建 `agy` 会话并丢弃服务端缓存
- `omp` 自 `v19.5.0` 起默认开启 idle compaction（阈值 `200000`，延时 `300` 秒）。当前将 `compaction.idleThresholdTokens` 提到 `275000`，减少停顿后的过早压缩；若后续桥接支持 `<context-window-rollover>` 或停用该插件，可再评估恢复实验性模式

## Guard 权限

同时用于 omp 与 pi（边界与重放见 [extensions/guard/README.md](./extensions/guard/README.md)）。全局权限 `~/.omp/agent/permissions.yaml` 与 `~/.pi/agent/permissions.yaml` 由 `omp/permissions.yaml` 生成；项目权限取 `.omp/permissions.yml` 或 `.pi/permissions.yml`（`.yml` 优先于 `.yaml`），按「内置 → 全局 → 项目」叠加，新会话生效。以 `-` 开头的条目仅在全局配置的 `deny_paths` 里移除内置路径规则（`deny_commands` 无法移除硬编码内置命令拦截），在项目配置里会被忽略（项目层只能追加，不能放宽）

```yaml
default_reason: "BLOCKED BY USER"
deny_commands:
  - pattern: "git add -A"
    reason: "请显式指定文件"
deny_paths:
  - "secrets/prod.key"
```
