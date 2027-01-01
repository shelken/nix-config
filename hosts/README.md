# 主机与设备拓扑

本目录登记所有受管物理机、虚拟机与路由器的系统配置入口。本文描述设备归属、平台层级与系统部署链路；集群内业务服务与流量架构见 `home-ops` 仓库的 `docs/ARCHITECTURE.md`

![主机与设备拓扑](../assets/svgs/hosts-topology.svg)

## 主机清单与管理边界

完整主机注册表见 [default.nix](./default.nix)，内网地址与 SSH 配置见 [vars/networking.nix](../vars/networking.nix)

| 主机                | 形态与承载                                | 平台                          | 配置入口                                            | 部署方式                                                          |
| ------------------- | ----------------------------------------- | ----------------------------- | --------------------------------------------------- | ----------------------------------------------------------------- |
| `mio`               | 物理机（主力开发机，`workstation`）       | nix-darwin (`aarch64-darwin`) | [mio/](./mio/default.nix)                           | 本机 `just sw` / `just hm`                                        |
| `ling`              | 物理机（独立桌面机，`gui`, 平时无须管理） | nix-darwin (`aarch64-darwin`) | [ling/](./ling/default.nix)                         | `just deploy ling`                                                |
| `sakamoto`          | 物理机（Mac 宿主，`desktop+homelab`）     | nix-darwin (`aarch64-darwin`) | [sakamoto/](./sakamoto/default.nix)                 | `just deploy sakamoto`                                            |
| `yuuko`             | 物理机（Mac mini，`desktop+homelab`）     | nix-darwin (`aarch64-darwin`) | [yuuko/](./yuuko/default.nix)                       | `just deploy yuuko`                                               |
| `sakamoto-k8s`      | Lima vz VM（宿于 `sakamoto`）             | NixOS (`aarch64-linux`)       | [k8s/sakamoto-k8s/](./k8s/sakamoto-k8s/default.nix) | `comin` 自动 `switch` / `just k8s::deploy`（`remoteBuild`）       |
| `yuuko-k8s`         | Lima vz VM（宿于 `yuuko`）                | NixOS (`aarch64-linux`)       | [k8s/yuuko-k8s/](./k8s/yuuko-k8s/default.nix)       | `comin` 自动 `switch` / `just k8s::deploy`（`remoteBuild`）       |
| `homelab-1`         | QEMU VM（宿于 `pve`）                     | NixOS (`x86_64-linux`)        | [k8s/homelab-1/](./k8s/homelab-1/default.nix)       | `comin` 自动 `switch` / `just k8s::deploy`（`remoteBuild`）       |
| `hk1box`            | 物理机（ARM 盒子，旁路由 / TS 路由）      | NixOS (`aarch64-linux`)       | [hk1box/](./hk1box/default.nix)                     | `comin` 自动 `switch` / `just deploy hk1box`（`remoteBuild`）     |
| `vps-cc`            | 云主机（公网边缘）                        | NixOS (`x86_64-linux`)        | [vps/vps-cc/](./vps/vps-cc/default.nix)             | `comin` 自动 `switch` / `just deploy vps-cc`（`remoteBuild`）     |
| `vps-oc-amd`        | 云主机（Oracle AMD 1c1g）                 | NixOS (`x86_64-linux`)        | [vps/vps-oc/amd-jp.nix](./vps/vps-oc/amd-jp.nix)    | `just deploy vps-oc-amd`（`homelab-1` 构建）                      |
| `vps-oc-arm`        | 云主机（Oracle ARM 2c12g）                | NixOS (`aarch64-linux`)       | [vps/vps-oc/arm-jp.nix](./vps/vps-oc/arm-jp.nix)    | `comin` 自动 `switch` / `just deploy vps-oc-arm`（`remoteBuild`） |
| `router-mine`       | 物理路由器（主路由）                      | OpenWrt / ImmortalWrt         | [router-mine/](./router-mine/default.nix)           | `just router::deploy`（nuci）                                     |
| `pve`、`router-f50` | 物理宿主机 / 上游出口                     | Proxmox VE / ZTE F50          | 非本仓管理                                          | 手动维护                                                          |

## 关键跨设备约定

- **Lima 宿主与节点配合**：`sakamoto` 与 `yuuko` 通过 `modules/features/homelab/lima-host.nix` 常驻 `socket_vmnet` 提供 `en0` 桥接，并由宿主 Home Manager 生成节点 `lima.yaml`；详见 [k8s/README.md](./k8s/README.md)
- **内网 DNS 边界**：`router-mine` 处于 IPv6 `ra = "relay"` 模式，无法剥离上游 `router-f50` 广播的不可用 RDNSS。3 台 k8s 节点在 [k8s-network.nix](../modules/features/homelab/k8s-network.nix) 经 `systemd-networkd` 锁定 `hk1box` 并关闭 RA `UseDNS`；2 台常驻内网的 Mac 宿主机经 `modules/features/homelab/homelab-dns.nix` 锁定 `Ethernet` 的 DNS 为 `hk1box` 并保留 `lan` 搜索域
- **私有 `secrets` 鉴权分层**：`workstation` 角色目前仅 `mio` 一台。Darwin 新机首次引导统一经 1Password 的 `op://Secrets/nix-secrets-ro/credential` 注入 `extra-access-tokens`，不在 sops 逐机添加引导 token；日常需本机拉取 `secrets` 的 `mio` 与 `yuuko` 复用各自 `hosts/<主机>.yaml` 中的 `github/cli-token`（由 `nix-access-tokens` 渲染至 `~/.config/nix/access-tokens.conf`）；`sakamoto` 与 `ling` 不持有该文件，日常由 `mio` 远程 `just deploy`；无人值守的 `comin` 主机（`vps-cc`、`vps-oc-arm`、`yuuko-k8s`、`sakamoto-k8s`、`homelab-1`、`hk1box`）走共享 `sops/secrets/comin.yaml` 中的 `comin/github-pat`
- **家庭 Tailscale 双入口 HA 与隧道隔离**：`hk1box`（`tag:router`）与集群内 `k8s-router` 同前缀通告 `192.168.6.0/24` 与 `192.168.69.0/24`，WG 模式双方及集群侧 Egress 代理均关闭 `acceptRoutes` 防路由环路，TS 模式由 `hk1box` 开启 `acceptRoutes` 并以 priority `5260` 保护规则隔离同前缀 HA；`hk1box` 离线时由 `k8s-router` 经 Multus IPv6 独立兜底回源；远程节点 `vps-oc-arm` 在 `k3s-remote-agent.nix` 阻断经 `wg0` 的 Tailscale UDP 流量，避免跨站隧道双层封装
- **单机与专项手册**：[k8s](./k8s/README.md)、[跨站双路切换](./remote-transport.md)、[router-mine](./router-mine/README.md)、[hk1box](./hk1box/README.md)、[sakamoto/apps](./sakamoto/apps/README.md)、[vps/vps-cc](./vps/vps-cc/README.md)、[vps/vps-oc](./vps/vps-oc/README.md)
