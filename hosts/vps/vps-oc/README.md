# Oracle Cloud VPS

本目录存放 Oracle Cloud Infrastructure（OCI）受管主机配置

## 节点清单

| flake 主机名 | 配置文件                   | 规格与平台                                           | 固件与引导                  | 构建方式                                      |
| ------------ | -------------------------- | ---------------------------------------------------- | --------------------------- | --------------------------------------------- |
| `vps-oc-amd` | [amd-jp.nix](./amd-jp.nix) | `VM.Standard.E2.1.Micro`（AMD 1c1g，`x86_64-linux`） | `UEFI_64`（`systemd-boot`） | `homelab-1` 原生构建（`remoteBuild = false`） |

## 首次装机（OCI 自定义镜像）

1c1g 内存不足以在目标机运行 `nixos-anywhere` 或本机编译，在 `homelab-1` 上生成 `.qcow2` 镜像后通过 OCI Custom Image 创建实例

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
5. 开机后确认：
   - `ssh root@<ip>` 登录成功
   - `df -h /` 已自动扩容至完整引导卷，`swapon --show` 显示 `zram0`

## 日常部署

在 `~/.ssh/specific` 配好 `vps-oc-amd` 别名（`User root` 或 `User shelken`）后，从 `mio` 执行：

```bash
just deploy vps-oc-amd
# 临时指定其他构建机
just deploy vps-oc-amd --builder <host>
```

命令自动在 `buildHost`（`homelab-1`）编译 `deploy-rs` 闭包并拉回 `mio`，再以 `fastConnection = false` 推送到 `vps-oc-amd` 并启用 magic rollback

## 服务与端口

- Hysteria2 由 `modules/features/network/hysteria2.nix` 原生运行，监听 `10357/udp`，密码与自签证书由共享文件 `sops/secrets/vps.yaml` 解密注入（依赖机上 `/var/lib/sops-nix/key.txt`）
- OCI 控制台 Subnet 的 Security List 放行入站全部协议（`0.0.0.0/0` 与 `::/0`），由机内 NixOS `networking.firewall` 统一管理开放端口
