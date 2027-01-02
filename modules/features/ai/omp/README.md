# omp

- `/export`：在 Web 页面查看完整上下文；`/hub`：查看 subagent 活动状态
- `plugins/install.sh` 将 `plugins/package.json` 拷入运行目录安装，避免写穿仓库工作树
- `models.yml` 的 `apiKey` 填环境变量名：OMP 的 `resolveConfigValue` 先查环境变量，查不到才当字面量

## Compaction 与 `omp-antigravity-bridge`

- [config.yml](./config.yml) 当前开启 `experimentalContextManagement: true` 试用实验性 rollover，并在 [plugins/package.json](./plugins/package.json) 固定指向 fork `shelken/omp-antigravity-bridge` 的提交：桥接在继续屏蔽 `new_context` 的同时，保留 rollover 附带的 `<experimental-context-notes>` 并在超出单轮预算时延后重试；待上游合入后切回主仓库
- `omp` 自 `v19.5.0` 起默认开启 idle compaction（阈值 `200000`，延时 `300` 秒）。当前 [config.yml](./config.yml) 将 `compaction.idleEnabled` 设为 `false` 关闭空闲压缩，并保留 `idleThresholdTokens: 275000` 供重新启用时参考

## Guard 权限

由 `@shelken/pi-guard` 包提供，同时用于 omp 与 pi（边界与重放见 [pi-guard README](https://github.com/shelken/pi-extensions/tree/main/extensions/pi-guard)）。全局权限 `~/.omp/agent/permissions.yaml` 与 `~/.pi/agent/permissions.yaml` 由 `omp/permissions.yaml` 生成；项目权限取 `.omp/permissions.yml` 或 `.pi/permissions.yml`（`.yml` 优先于 `.yaml`），按「内置 → 全局 → 项目」叠加，新会话生效。以 `-` 开头的条目仅在全局配置的 `deny_paths` 里移除内置路径规则（`deny_commands` 无法移除硬编码内置命令拦截），在项目配置里会被忽略（项目层只能追加，不能放宽）

```yaml
default_reason: "BLOCKED BY USER"
deny_commands:
  - pattern: "git add -A"
    reason: "请显式指定文件"
deny_paths:
  - "secrets/prod.key"
```
