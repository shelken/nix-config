# 跨站双路切换手册（WireGuard / Tailscale）

远程节点 `vps-oc-arm` 常驻保留 WireGuard（`wg0`）与 Tailscale（`tailscale0`）两条物理隔离链路，由单一开关决定 `k3s` 活跃承载面，另一条保持在线待命。统一参数入口见 [vars/networking.nix](../vars/networking.nix)（`bgp`、`cidrs`、`homeK8s`、`remote`）

## 拓扑与职责边界

| 链路         | 家庭入口                                   | 远程接口                               | 用途                                                                                                       |
| ------------ | ------------------------------------------ | -------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `wg`（默认） | `router-mine`（`wg_remote` / `10.99.0.1`） | `wg0`（`10.99.0.2`，MTU 1420）         | 承载 `k3s-remote-agent` 数据面与 `bgp-remote` 对等                                                         |
| `ts`（备选） | `hk1box`（`tag:router` / `100.97.3.185`）  | `tailscale0`（`100.97.2.2`，MTU 1280） | 常驻探针对比、`comin` 指标抓取；切换后承载 `k3s-remote-agent` 与经 `hk1box` BIRD2 中继的 `bgp-remote` 对等 |

- `wg-tailscale-guard`（[k3s-remote-agent.nix](../modules/features/homelab/k3s-remote-agent.nix)）在 `raw` 表阻断经 `wg0` 进出的 Tailscale UDP 流量，确保两条路径互不借道
- `comin` exporter 固定绑定 `100.97.2.2:4243`（[arm-jp.nix](./vps/vps-oc/arm-jp.nix)），其 `systemd` 依赖指向 `tailscaled-autoconnect.service`，避免开机 bind 地址失败；`home-ops` 侧经共享 `ProxyGroup/vps-egress` 的 `ts-vps-oc-arm.network.svc:4243` 走 Multus IPv6 直连抓取，不随切换改动
- 远程节点 Cilium MTU 固定为 `1266`（`1280 - 14B` 以太网头），仅作用于 `node-type: remote` 节点，不影响家庭三台节点的 `1400` 与 `hostNetwork` 入口

## 关键设计动因（Why）

- **`tailscale-route-guard`（`ip rule pref 5260`）**：Linux 上 Tailscale 的 `--accept-routes` 为全局布尔值。TS 模式必须开启 `acceptRoutes = true` 才能向 `vps-oc-arm` 转发 `10.42.2.0/24`，但 `k8s-router` 同时通告家庭网段以保留双入口 HA；`pref 5260` 排在 Tailscale `table 52`（`5270`）之前，强制家庭网段与 PodCIDR 查 `main` 表，防止 `hk1box` 自环
- **`tailscale-k8s-nosnat` 排除 `router-mine`**：`hk1box` 为兼容普通回家设备维持全局 `snatSubnetRoutes = true`，通过 `priority 90` 仅对发往 K8s 节点、API VIP、LB 与 PodCIDR 的跨站流量清除 `0x00040000` 标记以保留真实源 IP；`router-mine` 的 `dnsmasq` 启用了 `localservice = "1"`，排除 `192.168.6.1` 后 DNS 查询仍 SNAT 为 `192.168.6.3`，防止 `coredns-remote` 查询被静默丢弃
- **`hk1box` 静态直连家庭 PodCIDR**：`hosts/hk1box/bird.nix` 从 `homeK8s.nodes` 生成三条直连节点 LAN IP 的静态路由，且对 `router-mine` 只导出 `proto = "vps_oc_arm_ts"` 与 `100.97.2.2/32`，避免经 `router-mine` 非对称转发触发 `drop_invalid = "1"`
- **`tailscaled-set` 随 switch 生效**：nixpkgs 默认将该单元设为 `Type=oneshot`（无 `RemainAfterExit`）且仅 `WantedBy=tailscaled.service`，`extraSetFlags` 变更时 `switch-to-configuration` 不会重跑；`shelken.tailscale` 补充 `wantedBy`/`after = [ "multi-user.target" ]`、`stopIfChanged = false` 与 `RemainAfterExit = true`，使首次部署即拉起且后续参数变更自动重启生效，同时不阻塞离线开机

## 一次性上线前置

1. 协同合并 `nix-config` 与 `home-ops` 对应 PR，等待 Flux 同步完成
2. 部署 `hk1box`、`router-mine` 与 `vps-oc-arm`；首次启用 `ProxyGroup/vps-egress` 会新建 `vps-egress-0` 设备，`vps-cc` 指标与 Gatus 探测存在数秒闪断
3. 首次应用 `CiliumNodeConfig/remote-node-mtu`（`1266`）后，删除重建 `vps-oc-arm` 节点上的 `cilium` agent Pod 与既有工作负载 Pod，使新 MTU 生效
4. 启动 `ts-stage2-probe` 与 `25s` 保活 timer，先在 WG 模式采集热路径对比基线（`/var/lib/ts-stage2-probe/samples-v2.jsonl`，历史冷启动样本保留在 `samples.jsonl`）
5. Tailscale 子网路由审批（二选一，只需一次）：
   - 推荐：预先在 Tailscale ACL 配置 `autoApprovers` 放行以下 4 条 `/24`
   - 或者：在第一次切换至 TS 模式并部署 `hk1box` 与 `vps-oc-arm` 后，到管理后台批准刚出现的 4 条待审批路由
   - `hk1box`：`10.42.0.0/24`、`10.42.1.0/24`、`10.42.5.0/24`
   - `vps-oc-arm`：`10.42.2.0/24`

## 日常切换步骤（`wg` ↔ `ts`）

仅需修改 2 处，无需改动 `comin`、`scrapeconfig` 或 MTU：

1. `nix-config`：修改 `vars/networking.nix` 中 `remote.transport`（`"wg"` 或 `"ts"`），提交并部署 `hk1box`、`vps-oc-arm` 与 3 台本地 K8s 节点
2. `home-ops`：修改 `k8s/apps/kube-system/cilium/app/networks.yaml` 中 `bgp-remote` peer 并提交等待 Flux 同步
   - `wg` 模式：`peerASN: 64513`、`peerAddress: 10.99.0.1`
   - `ts` 模式：`peerASN: 64515`、`peerAddress: 100.97.3.185`

> 切换期间 `k3s-agent` 与 BGP 会短暂重收敛；TS 模式下 `wg0` 仅保留 `10.99.0.1/32` 路由，主路由对 `hk1box → 10.99.0.2` ICMP 探针做定向 SNAT 至 `10.99.0.1`；切回 WG 时远程节点显式传递 `--advertise-routes=` 与 `--snat-subnet-routes=true` 清除历史通告

## 验收与回退

- **控制面与 BGP**
  ```bash
  kubectl --context home get node vps-oc-arm -o wide
  ssh hk1box 'birdc show protocols all'
  ssh router-mine 'birdc show protocols all'
  ```
- **TS 模式策略路由与 SNAT 豁免**
  ```bash
  ssh hk1box 'ip rule show | grep 5260'
  ssh hk1box 'nft list table ip tailscale-k8s-nosnat'
  ssh hk1box 'systemctl status tailscaled-set.service'
  ```
- **跨站 DNS 与探针**
  - 在 `vps-oc-arm` 上运行的 Pod 核验 `*.ooooo.space` 与 `*.lan` 经 `coredns-remote` 解析正常
  - 查看 `hk1box` 的 `/var/lib/ts-stage2-probe/samples-v2.jsonl`，确认 `active_transport`、`rtts_ms`、MTU/DF 与 `peer_after` 符合预期（`ts_tcp.expected_active` 恒为 `true`，`wg_tcp.expected_active` 恒为 `false`）
- **回退**：将 `remote.transport` 与 `bgp-remote` peer 改回原值并重新部署同步即可
