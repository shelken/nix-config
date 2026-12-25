# Oracle Cloud VPS

本目录存放 Oracle Cloud Infrastructure（OCI）受管主机配置

## 节点清单

| flake 主机名 | 配置文件                   | 规格与平台                                           | 固件与引导                  | 构建方式                                      |
| ------------ | -------------------------- | ---------------------------------------------------- | --------------------------- | --------------------------------------------- |
| `vps-oc-amd` | [amd-jp.nix](./amd-jp.nix) | `VM.Standard.E2.1.Micro`（AMD 1c1g，`x86_64-linux`） | `UEFI_64`（`systemd-boot`） | `homelab-1` 原生构建（`remoteBuild = false`） |
| `vps-oc-arm` | [arm-jp.nix](./arm-jp.nix) | `VM.Standard.A1.Flex`（ARM 2c12g，`aarch64-linux`）  | `UEFI`（`systemd-boot`）    | 目标机原生构建（`remoteBuild = true`）        |

## 首次装机（ARM：`nixos-anywhere` 两阶段安装）

`vps-oc-arm` 内存充足，直接走 [just/anywhere.just](../../../just/anywhere.just) 原地切换为 NixOS（Ubuntu 初始镜像拦截直连 `root`，阶段一用 `ubuntu@<ip>` 触发免密 `sudo`）。因 `vps` 角色默认关闭公网 SSH，安装前需按 [VPS 指南](../../../docs/user-guide/05-vps.md) 准备 `$EXTRA` 随装目录并注入主机 age 私钥（`/var/lib/sops-nix/key.txt`），开机后自动解密 `sops/secrets/tailscale.yaml` 加入 tailnet

```bash
# 准备随装密钥目录（重装时可一并带入 tailscaled.state）
EXTRA=$(mktemp -d)
install -d -m 700 "$EXTRA/var/lib/sops-nix"
install -m 600 <vps-oc-arm 的 age 私钥文件> "$EXTRA/var/lib/sops-nix/key.txt"

# 阶段一：切入 kexec 安装环境（不碰磁盘；加 --remote-download 由 OCI 直下 kexec 镜像，ARM 过渡较慢，可用 OCI Serial Console 观察）
just anywhere::kexec vps-oc-arm ubuntu@<ip> --remote-download

# 阶段一后核对：确认进入 nixos-installer、盘符为 /dev/sda
ssh -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no root@<ip> 'hostname; lsblk'

# 阶段二：disko 分区、目标机远程构建、注入随装目录并重启
just anywhere::install vps-oc-arm <ip> "$EXTRA"
rm -r "$EXTRA"
```

装机重启后在 Tailscale 控制台确认新节点 IP 并更新 `~/.ssh/specific`（端口 `60223`），清理旧主机指纹后执行一次 `just deploy vps-oc-arm` 补齐 deploy-rs 激活器

## 首次装机（AMD：OCI 自定义镜像）

1c1g 内存不足以在目标机运行 `nixos-anywhere` 或本机编译，在 `homelab-1` 上生成 `.qcow2` 镜像后通过 OCI Custom Image 创建实例

因 `vps` 角色已关闭公网 SSH 且镜像不内置主机 age 私钥，首次引导需临时放开一次公网 SSH：生成镜像前在 [amd-jp.nix](./amd-jp.nix) 临时加入 `services.openssh.openFirewall = lib.mkForce true;`（勿提交），待首次开机注入密钥并完成 Tailscale 入网后再撤销

```bash
# 生成 UEFI QCOW2 镜像（自动走 hosts/default.nix 中声明的 buildHost = homelab-1）
just gen-image vps-oc-amd qemu-efi

# 压缩上传体积（约 700 MiB）
just gen-image vps-oc-amd qemu-efi --compress
```

生成的镜像默认落盘到 `~/.local/share/nix-images/vps-oc-amd/`，脚本同时输出闭包体积、虚拟容量与实际磁盘占用

### OCI 控制台导入与创建实例

1. 在 **Storage → Object Storage & Archive Storage → Buckets** 建桶并上传 `.qcow2`（Always Free 含 20 GiB 免费额度）
2. 前往 **Compute → Custom Images → Import image**：
   - 来源选 **Import from an Object Storage bucket**，选中刚上传的桶与对象
   - Operating system：`Linux`
   - Image type：`QCOW2`
   - Launch mode：`Paravirtualized mode`
3. 镜像状态变为 **Available** 后，点进详情页执行 **Edit image capabilities**：
   - **Firmware**：取消勾选 `BIOS`，仅保留 `UEFI_64`（关闭 Secure Boot）
   - 确认引导卷与 NIC 为 `PARAVIRTUALIZED`，兼容形状包含 `VM.Standard.E2.1.Micro`
   - 此时可删除 Object Storage 桶内的原始 `.qcow2` 释放额度
4. 使用该 Custom Image 直接 **Create Instance**（OCI 不允许跨操作系统原地执行 Replace Boot Volume）
5. 开机后完成首次引导与收口：
   - 经临时公网端口 `ssh -p 60223 root@<公网IP>` 登录，确认 `df -h /` 已自动扩容至完整引导卷且 `swapon --show` 显示 `zram0`
   - 写入主机 age 私钥至 `/var/lib/sops-nix/key.txt`（目录 `700`、文件 `600`）并执行 `systemctl restart sops-install-secrets tailscaled-autoconnect`
   - 确认节点已在 Tailscale 入网且可经 `ssh -p 60223 root@<tailscale-ip>` 登录，将 `~/.ssh/specific` 的 `vps-oc-amd` 指向该 Tailscale IP 与端口 `60223`
   - 撤销 [amd-jp.nix](./amd-jp.nix) 的临时 `openFirewall` 覆盖，执行 `just deploy vps-oc-amd` 关闭公网 SSH 并补齐 deploy-rs 激活器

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
- Hysteria2 运行在 `vps-oc-arm`（已从 `vps-oc-amd` 迁出），由 `modules/features/network/hysteria2.nix` 原生运行，监听 `10357/udp`，带宽上限 `200 mbps`，密码与自签证书由共享文件 `sops/secrets/vps.yaml` 解密注入（依赖机上 `/var/lib/sops-nix/key.txt`）
- `vps-oc-arm` 通过 `modules/features/homelab/k3s-remote-agent.nix` 经跨站 WireGuard（`wg0`，`10.99.0.2/30`，MTU 1420）以远程节点（标签 `node-type=remote`，污点 `node-type=remote:NoSchedule`）加入家庭 `home` 集群，直连源站拉取镜像，关闭 zramSwap；公网防火墙放行 `80/tcp`、`443/tcp`、`443/udp`（供集群内 `caddy-remote` `hostNetwork` 监听）、`27419/udp`（WireGuard）、`41641/udp`（Tailscale）及 Hysteria2 端口
- `vps-oc-arm` 已启用 `comin` 自动跟随 `main` 切换，依赖 `sops/secrets/comin.yaml` 解密渲染 `/run/secrets/rendered/nix-access-tokens.conf`；鉴权协议切换时的引导注意点见 [VPS 指南](../../../docs/user-guide/05-vps.md)
- `vps-oc-amd` 不接入 `comin`：1c1g 规格不足以在本机稳定完成 `comin` 的 `nix eval` 与构建（易触发 OOM），统一由 `homelab-1` 构建并经 `just deploy vps-oc-amd` 推送
- OCI 控制台 Subnet 的 Security List 放行入站全部协议（`0.0.0.0/0` 与 `::/0`），由机内 NixOS `networking.firewall` 统一管理开放端口
