# Darwin 主机 sops 密文按主机隔离

日期 2026-12-03

三台 Darwin 主机原先共用 `secrets.nix` 中的 `sops/secrets/shelken/default.yaml`，并在 `.sops.yaml` 末尾通过通配规则同时向三台主机授权，导致非主开发机也能解密全部个人与服务凭据；同时 `shelken.secrets.enable` 兼任固定凭据开关，迫使不需要 `gh` 登录或 `op` token 的主机也依赖这些键。现在 Darwin 密文按主机拆分并与 NixOS 侧统一，底座与业务消费者彻底解耦

## 规则

- 每台启用 sops 的 Darwin 主机必须拥有独立的 `sops/secrets/hosts/<主机>.yaml`，并在 `hosts/<主机>/home.nix` 中设置 `sops.defaultSopsFile = mylib.mkSopsFile "hosts/<主机>.yaml"`
- `shelken.secrets.enable` 必须仅表示该主机持有 age 密钥，用于底座配置与消费端断言，不得再隐式声明具体业务凭据或模板
- 业务功能与主机配置必须遵循「谁消费谁声明」：各自通过 `sops.secrets` 声明自身依赖的键，不再使用绑定固定路径的封装函数；键存在性由 `sops-nix` 的 `validateSopsFiles` 在构建期校验
- 少数跨 Darwin 主机复用的个人凭据（如 `op/service-account-token`、`github/cli-token`）可以按主机复制到各自 `hosts/<主机>.yaml` 中，作为 [ADR 0011](./0011-secret-source-by-consumer.md) 多机共享单文件规则的 Darwin 侧例外，以维持单机单文件边界与独立吊销粒度；该例外不得扩展至跨主机共享的服务或功能模块机密（如 `niks3`、`kopia`、`openlist`、`cloudflare`），后者仍必须遵循 ADR 0011 使用单份共享 sops 文件并显式声明 `sopsFile`
- `secrets.nix/.sops.yaml` 必须采用 fail-closed 策略，不得保留通配兜底规则；每份主机密文必须配置显式 `creation_rules`，接收方仅限管理员公钥与该主机自身公钥
- `sec-run` 必须读取默认符号链接路径 `${config.sops.defaultSymlinkPath}/op/service-account-token`；当缺少 `op` 或既未设置 `OP_SERVICE_ACCOUNT_TOKEN` 又无可读 token 文件时，应当跳过 `op` 解析，仅加载 `$HOME/.specific.zsh` 并直接 `exec` 目标命令

## 考虑过的替代方案

- 继续共用 `shelken/default.yaml`，只在 Nix 侧拆细功能开关。无法收窄 age 解密边界，任一台 Darwin 主机被攻破仍可解开全部个人凭据
- 为跨主机共享的用户凭据另建角色或功能级 sops 文件（如 `workstation.yaml`、`ai.yaml`）。功能组合与主机角色存在交叉，会引入多份 `sopsFile` 叠加声明，破坏 `defaultSopsFile` 单文件模型
- 在 `secrets` 底座继续无条件声明 `op/service-account-token` 与 `gh-hosts.yml`。迫使仅运行容器服务、不需要这些凭据的 Darwin 主机冗余持有个人 token
