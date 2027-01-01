# Oracle Cloud VPS

本目录存放 Oracle Cloud Infrastructure（OCI）受管主机配置

## 节点清单

| flake 主机名 | 配置文件                   | 规格与平台                                           | 固件与引导                  | 构建方式                                      |
| ------------ | -------------------------- | ---------------------------------------------------- | --------------------------- | --------------------------------------------- |
| `vps-oc-amd` | [amd-jp.nix](./amd-jp.nix) | `VM.Standard.E2.1.Micro`（AMD 1c1g，`x86_64-linux`） | `UEFI_64`（`systemd-boot`） | `homelab-1` 原生构建（`remoteBuild = false`） |
| `vps-oc-arm` | [arm-jp.nix](./arm-jp.nix) | `VM.Standard.A1.Flex`（ARM 2c12g，`aarch64-linux`）  | `UEFI`（`systemd-boot`）    | 目标机原生构建（`remoteBuild = true`）        |

## 首次装机（ARM：`nixos-anywhere` 两阶段安装）

`vps-oc-arm` 内存充足，直接走 [just/anywhere.just](../../../just/anywhere.just) 原地切换为 NixOS（Ubuntu 初始镜像拦截直连 `root`，阶段一用 `ubuntu@<ip>` 触发免密 `sudo`）。阶段二 `just anywhere::install` 会自动从 `secrets.nix/sops/secrets/age.yaml` 注入主机私钥（`/persist/var/lib/sops-nix/key.txt`），重装需保留 `tailscaled.state` 等持久化状态时可先用 `just anywhere::extract-extra` 提取随装目录再作为第 3 参数传入

```bash
# 阶段一：切入 kexec 安装环境（不碰磁盘；加 --remote-download 由 OCI 直下 kexec 镜像，ARM 过渡较慢，可用 OCI Serial Console 观察）
just anywhere::kexec vps-oc-arm ubuntu@<ip> --remote-download

# 阶段一后核对：确认进入 nixos-installer、盘符为 /dev/sda
ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no root@<ip> 'hostname; lsblk'

# 阶段二：disko 分区、目标机远程构建、自动注入 age 私钥并重启
just anywhere::install vps-oc-arm <ip>
```

装机重启后在 Tailscale 控制台确认新节点 IP 并更新 `~/.ssh/specific`（端口 `60223`），清理旧主机指纹后执行一次 `just deploy vps-oc-arm` 补齐 deploy-rs 激活器

## 首次装机（AMD：通用 UEFI VM 镜像 + `--bootstrap` 接管）

1c1g 内存不足以在目标机运行 `nixos-anywhere` 或本机编译，先在 `homelab-1` 生成不含密钥与生产配置的通用 NixOS Btrfs UEFI VM 镜像（含 `@root`/`@home`/`@nix`/`@log`/`@persist` 子卷，默认挂载 `/persist` 且不启用回滚）上传 OCI Custom Image（一次生成，长期复用），建好实例后经 `just deploy --bootstrap` 一步注入私钥并切入正式生产配置（切换后启用 `@root` 启动回滚与 `impermanence`）

```bash
# 生成通用 x86_64 UEFI QCOW2 镜像（默认走 homelab-1 构建，加 --compress 压缩上传体积）
just gen-image --compress
```

镜像落盘到 `~/Downloads/nixos-efi-x86_64.qcow2`，脚本同时输出闭包体积、虚拟容量与实际磁盘占用

### OCI 控制台导入与首次接管

1. 在 **Storage → Object Storage & Archive Storage → Buckets** 建桶并上传 `nixos-efi-x86_64.qcow2`（Always Free 含 20 GiB 免费额度）
2. 前往 **Compute → Custom Images → Import image**：
   - 来源选 **Import from an Object Storage bucket**，选中刚上传的桶与对象
   - Operating system：`Linux`
   - Image type：`QCOW2`
   - Launch mode：`Paravirtualized mode`
3. 镜像状态变为 **Available** 后，点进详情页执行 **Edit image capabilities**：
   - **Firmware**：取消勾选 `BIOS`，仅保留 `UEFI_64`（关闭 Secure Boot）
   - 确认引导卷与 NIC 为 `PARAVIRTUALIZED`，兼容形状包含 `VM.Standard.E2.1.Micro`
   - 此时可删除 Object Storage 桶内的原始 `.qcow2` 释放额度；该 Custom Image 不含密钥与主机配置，可长期保留复用
4. 使用该 Custom Image 直接 **Create Instance**。在已有 NixOS 实例上用 [Replace boot volume](https://docs.oracle.com/en-us/iaas/Content/Compute/Tasks/replacingbootvolume.htm) 换盘时，若 **Select from a list** 提示操作系统不匹配，开启 **Preserve boot volume**，改选 **Image → Input OCID** 并填入新 NixOS 镜像的 OCID。OCI 不支持跨 Linux 发行版换盘
5. 实例开机后接管为 `vps-oc-amd`（使用 `--boot` 避开热切换时通用镜像已生成的 `/etc/ssh/ssh_host_*` 与 `/etc/machine-id` 触发 `impermanence` 挂载冲突并返回失败）：
   ```bash
   just deploy vps-oc-amd --bootstrap <公网IP> --boot
   ```
   首次连接公网 IP 时会提示核对并确认主机 SSH 指纹（可对照 OCI Serial Console 校验），确认后在本次流程内锁定该指纹，随后自动从 `age.yaml` 写入 `/persist/var/lib/sops-nix/key.txt` 并在 `homelab-1` 构建写入下次启动配置。完成后从 OCI 控制台重启实例（或经 SSH 执行 `reboot`），首次重启会触发 `btrfs-rollback` 并在干净 `@root` 上启用正式配置（生成并持久化永久 SSH 主机密钥、解密 `tailscale.yaml` 入网、切 SSH `:60223`、关闭公网 SSH 并启用 `zram0`）。若重启后未入网，可通过 OCI Serial Console 使用 sops root 口令登录排查，或重建实例重跑上述命令
6. 在 Tailscale 控制台确认新节点 IP 后，将 `~/.ssh/specific` 的 `vps-oc-amd` 指向该 Tailscale IP 与端口 `60223`，登录核对 `df -h /`、`swapon --show` 与 `btrfs subvolume list /`

## 日常部署

在 `~/.ssh/specific` 配好 `vps-oc-amd` 与 `vps-oc-arm` 别名（指向各自 Tailscale IP、端口 `60223`、`User root`）后，从 `mio` 执行：

```bash
just deploy vps-oc-amd
# 临时指定其他构建机
just deploy vps-oc-amd --builder <host>
```

命令自动在 `buildHost`（`homelab-1`）编译 `deploy-rs` 闭包并拉回 `mio`，再以 `fastConnection = false` 推送到 `vps-oc-amd` 并启用 magic rollback

## 服务与端口

- 管理面统一由 `modules/profiles/vps.nix` 接管：自动经 `sops/secrets/tailscale.yaml` 加入 Tailscale（放行 `41641/udp`），关闭公网 SSH 放行，仅经 `tailscale0` 信任接口访问 SSH（端口 `60223`）
- Hysteria2 运行在 `vps-oc-arm`（已从 `vps-oc-amd` 迁出），由 `modules/features/network/hysteria2.nix` 原生运行，监听 `10357/udp`，带宽上限 `200 mbps`，密码与自签证书由共享文件 `sops/secrets/vps.yaml` 解密注入（依赖机上 `/persist/var/lib/sops-nix/key.txt`）
- `vps-oc-arm` 通过 `modules/features/homelab/k3s-remote-agent.nix` 经跨站 WireGuard（`wg0`，`10.99.0.2/30`，MTU 1420）以远程节点（标签 `node-type=remote`，污点 `node-type=remote:NoSchedule`）加入家庭 `home` 集群，直连源站拉取镜像，不启用 zram（仅保留零 swap 断言）；公网防火墙放行 `80/tcp`、`443/tcp`、`443/udp`（供集群内 `caddy-remote` `hostNetwork` 监听）、`27419/udp`（WireGuard）、`41641/udp`（Tailscale）及 Hysteria2 端口；同时在 nftables `wg-tailscale-guard` 表（raw 优先级）阻断经 `wg0` 进出的 Tailscale UDP 流量，默认 WG 模式下断言禁止开启 `--accept-routes`（切换至 TS 模式时由 `k3s-remote-agent.nix` 启用 `acceptRoutes = true`、`routingFeatures = "server"` 并通告 `remotePodCidr`，同时将 `wg0` `allowedIPs` 收敛为仅 `10.99.0.1/32`），确保跨站 WireGuard 与 Tailscale 路径隔离（切换步骤见 [跨站双路切换手册](../../remote-transport.md)）
- `vps-oc-arm` 已启用 `comin` 自动跟随 `main` 切换，依赖 `sops/secrets/comin.yaml` 解密渲染 `/run/secrets/rendered/nix-access-tokens.conf`；鉴权协议切换时的引导注意点见 [VPS 指南](../../../docs/user-guide/05-vps.md)
- `vps-oc-amd` 不接入 `comin`：1c1g 规格不足以在本机稳定完成 `comin` 的 `nix eval` 与构建（易触发 OOM），统一由 `homelab-1` 构建并经 `just deploy vps-oc-amd` 推送
- OCI 控制台 Subnet 的 Security List 放行入站全部协议（`0.0.0.0/0` 与 `::/0`），由机内 NixOS `networking.firewall` 统一管理开放端口
