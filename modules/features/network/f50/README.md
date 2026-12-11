# f50

ZTE F50 随身 Wi-Fi 的全局控制 CLI（`f50`），支持查看状态与蜂窝重连/断连，运行时通过 1Password 读取密码，不依赖 `home-ops` 或 BWS。

## 用法

```bash
f50 status
f50 status --json
f50 reconnect
f50 disconnect
f50 connect
```

- 默认连接 `router-f50.lan`（可通过 `ZTE_HOST` 或 `--host` 覆盖）
- 内置私有 `curl`、`jq`、`gum`（仅作 `runtimeInputs`，不污染全局 PATH），使用 `curl` cookie jar 维护登录会话

## 密钥

- F50 管理密码存放在 1Password `Projects/nix-config` 的 `f50-password` 字段（路径 `op://Projects/nix-config/f50-password`）
- 运行时通过 `env -u OP_SERVICE_ACCOUNT_TOKEN op read` 经 1Password 桌面 App + Touch ID 读取，不落盘，也可通过 `ZTE_PASSWORD` 或 `--password` 临时覆盖

## 协议说明

- 状态流：`login -> disconnect -> connect -> verify realtime_time`
- `CONNECT_NETWORK` / `DISCONNECT_NETWORK` 属于受保护 POST，每次请求前都需重新拉取 `RD` 并重算 `AD`（复用旧 `AD` 会返回 HTTP 200 空响应）
