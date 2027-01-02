# 求值期不依赖构建（无 IFD）

日期 2026-11-17

求值期依赖构建（IFD）会破坏在一台机器求值、在另一台机器构建的跨平台装机流程。仓库禁止任何求值期 IFD

## 规则

- Nix 求值期不得读取任何 derivation 的构建输出，不得解析 YAML
- 依赖 YAML 或生成结果的产物必须移到构建期（`runCommand`）或运行时生成

## 后果

- 排查入口为 `just check-ifd`；CI 的 `lint.yml` 用 `--override-input secrets path:./tests/stub-secrets --fail-on-skip` 运行同一检查，跳过主机同样失败
- 本地 `just check-ifd` 默认仍允许跳过读不到私有 secrets 的主机
