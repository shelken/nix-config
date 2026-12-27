# router-mine

## 引入原则

- 适用于 OpenWrt 及其衍生系统，更换路由器时可直接迁移
- 收录路由器核心职责必需的配置（防火墙、DHCP、DNS）、与 `home-ops` 联动配置以及明确需要的服务（如 watchcat）
- 同一服务的关联配置内聚在同一文件或同一目录

## 命名约定

- 规则与段的 `name` 只用 ASCII，不用中文：nuci diff 会按字节把非 ASCII 显示为乱码，导致 `just router::preview` 始终报出伪变更

## 顺序约定

- 凡跨文件合并且存在先后顺序语义的配置（如 `firewall.rule` 等有序匿名列表，以及策略路由等），不要依赖模块 `imports` 顺序，优先显式声明顺序（匿名列表用 `lib.mkOrder <整数>`，路由规则标明 `priority`）
- 稳定基础规则靠前、常增删的业务规则靠后，减少 `nuci` 按匿名下标对比产生的位置噪声；`firewall.rule` 的显式 `lib.mkOrder` 约束由 `lint/rules/router-explicit-firewall-rule-order.yml` 强制校验

## 升级保留文件

在需要保留的 `uci.files` 条目中设置 `keep = true;`，[sysupgrade.nix](system/sysupgrade.nix) 会将路径写入 `/etc/sysupgrade.conf`。下发后在路由器上运行 `sysupgrade -l` 核对清单

## 热点救灾切换

`wireless.nix` 的 STA 热点接口（默认 `disabled = "1"`）与 `dhcp.nix` 的 `hotspot` 段（`ra/ndp = "relay"`）用于主链路不可用时手动切换为手机热点出口：

1. 在 LuCI 中停用 `wan` / `wan6`
2. 启用热点 STA Wi-Fi 接口连接上游热点
3. 将 IPv6 中继的 `master` 从 `wan` 切换为 `hotspot` / `hotspot_v6`

恢复主链路时反向操作；当前启用热点中继时也允许部署，`just router::push` 会按声明关闭 STA 接口（可能导致断网），建议先切回 `wan` 并停用 STA 接口后再执行
