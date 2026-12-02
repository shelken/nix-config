# Oracle Cloud VPS

本目录存放 Oracle Cloud Infrastructure（OCI）受管主机配置。

## 节点清单

| flake 主机名 | 配置文件                   | 规格与平台                                           | 固件与引导                  | 构建方式                                      |
| ------------ | -------------------------- | ---------------------------------------------------- | --------------------------- | --------------------------------------------- |
| `vps-oc-amd` | [amd-jp.nix](./amd-jp.nix) | `VM.Standard.E2.1.Micro`（AMD 1c1g，`x86_64-linux`） | `UEFI_64`（`systemd-boot`） | `homelab-1` 原生构建（`remoteBuild = false`） |

## 首次装机（OCI 自定义镜像）

1c1g 内存不足以在目标机运行 `nixos-anywhere` 或本机编译，改为在 `homelab-1` 上生成 `.qcow2` 镜像后通过 OCI 替换引导卷：

```bash
# 生成 UEFI QCOW2 镜像（自动走 hosts/default.nix 中声明的 buildHost = homelab-1）
just gen-image vps-oc-amd qemu-efi

# 如需压缩上传体积，可追加 --compress
just gen-image vps-oc-amd qemu-efi --compress
```

生成的镜像默认落盘到 `~/.local/share/nix-images/vps-oc-amd/`，脚本同时输出闭包体积、虚拟容量与实际磁盘占用。

### OCI 控制台导入与替换引导卷

1. 将 `.qcow2` 上传至 OCI Object Storage Bucket。
2. 前往 **Compute → Custom Images → Import Image**：
   - Image type：`QCOW2`
   - Launch mode：`Paravirtualized mode`
   - Firmware：`UEFI_64`（关闭 Secure Boot），确认兼容形状包含 `VM.Standard.E2.1.Micro`
3. 在实例详情页执行 **Replace Boot Volume**（或使用该镜像新建实例）。
4. 首次启动后确认：
   - OCI Serial Console 输出正常（`console=ttyS0`）
   - `ssh root@<ip>` 使用 `mio` 密钥登录成功
   - `df -h /` 已自动扩容至完整引导卷，`swapon --show` 显示 `zram0`

## 日常部署

配好 `vps-oc-amd` 的 SSH 别名后，从 `mio` 直接执行：

```bash
just deploy vps-oc-amd
# 临时指定其他构建机：
just deploy vps-oc-amd --builder <host>
```

命令会自动在 `buildHost`（`homelab-1`）编译 `deploy-rs` 闭包并拉回 `mio`，再以 `fastConnection = false` 推送到 `vps-oc-amd`（官方缓存包由目标机直连 `cache.nixos.org` 下载）并启用 magic rollback。上线并确认 SSH 可达后，将 `hosts/default.nix` 中的 `deployDiff = false` 移除以纳入 `just deploy-diff` / `just deploy-all`。
