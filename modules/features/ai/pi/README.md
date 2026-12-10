# Pi 配置

## 自动压缩阈值

`settings.json` 的 `compaction.modelOverrides` 由 `just ai::pi-compaction` 回填，不要手改；增删 `enabledModels` 后跑一次，阈值与预留下限改 `utils/script/just/sync_pi_compaction.py` 开头

## 后台 shell

选用 `pi-background`：任务结束即在下一次模型调用前经 `steer` 投递（`@pify/shell-background` 会攒到整轮结束才发，反复唤醒已汇报的子代理）；也不用精简版 `@shelken/pi-background-lean`，其压短规则后模型会改成重定向并 `sleep` 轮询，单次多余往返成本远高于每轮省下的 ~800 缓存 tokens

- 前台 `bash` 超 120 秒自动转后台（阈值写死在插件源码，无配置项），`timeout` 到点同样转后台而非杀进程
- 后台结果仅带末 20 行与完整日志路径，会话结束时仍在运行的后台任务会被杀掉

## 输出截断

`extensions/line-cap.ts` 补齐 pi 内置 bash 的限制（内置只限总量、不限单行且仅留尾部）；被截原文按内容哈希存于 `~/.pi/agent/line-cap/`（不自动清理），不处理 `read` 以免模型照残缺源码行做 `edit`

## Antigravity ACP

选用 `pi-agy-acp`（通过本机官方 `agy` CLI 提供 `antigravity-acp` provider），弃用 `pi-antigravity-acp-provider`，原因如下：

- 外置 `agy` CLI 模式不够成熟、适配不到位（外部 `agy acp` 忽略 `_meta.antigravity.{enabledTools,disabledTools}`，且跨重启会话续接等边缘行为不稳定）
- 混入过多 `agy` 内置工具，难以干净隔离，仅靠 Pi 工具边界不够清晰
- 图片读取体验割裂：内置托管版（1.5.2）读图麻烦，外置新版适配仍不完善；`pi-agy-acp` 将工具返回的图片直接转为 ACP 原生 image block，并用隔离的 `PI_AGY_HOME` + `--agent pi-bridge`（`tools: []`）彻底移除 `agy` 内置工具

认证直接复用本机 `agy` 登录（先执行 `agy` 或无头环境下 `agy acp --login`）；状态目录默认位于 `~/.pi/agent/cache/antigravity-acp`（可通过 `PI_AGY_HOME` 覆写），常用配置变量为 `PI_AGY_COMMAND`、`PI_AGY_QUOTA_DISPLAY`、`AGY_CLI_AUTO_COMPACT_OVERRIDE`、`PI_AGY_DEBUG`，会话内提供 `/agy-acp [status|quota|refresh|reset]`。
