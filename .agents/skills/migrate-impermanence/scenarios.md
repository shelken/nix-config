# 迁移特殊场景

## 宿主与数据盘

- **Lima**：回滚点（`no-autostart` 与 APFS 克隆）及 Longhorn 附加盘隔离流程见 [k8s 节点手册](../../../hosts/k8s/README.md)。先用 `df` 与 `realpath` 核对实例目录和 `~/.lima/_disks` 是否位于同一文件系统；`~/.lima/_disks` 软链指向外置盘时，跨卷 `cp -c` 会静默退回物理复制并占满内置盘，需在各自所在卷内调用同卷克隆（如 `clonefile(2)`）并核对可用空间未骤降。APFS 克隆与源盘共用宿主盘，宿主盘故障风险需另有副本
- **PVE**：停机快照与同盘 `tar --sparse` 中转流程见 [k8s 节点手册](../../../hosts/k8s/README.md)。保留旧盘时先确认新盘可独立引导。清理旧盘前核对所有 VM、容器、快照引用、打开计数、当前引导顺序及业务健康；`qm disk unlink` 对 `unusedN` 会直接物理删除；LVM thin 按池实际用量变化确认回收空间
- **厂商 eMMC**：MPT 偏移、eMMC 前段与硬件引导分区备份、救援 U 盘流程见 [hk1box 手册](../../../hosts/hk1box/README.md)。抹盘前核对 disko 实际写入范围，与厂商保留区重叠时立即停步

## 切换与连接

- [kexec 入口](../../../utils/script/just/anywhere-kexec.sh) 优先在目标机构建主机的 `system.build.kexecBoot`；依赖定制 `dtb` 的 ARM 设备先在有救援 U 盘兜底时验证无损切入与返回，不盲用通用 `aarch64` 镜像。远端机房带宽优于本机上行时追加 `--remote-download`（或用 `kexec-cache.sh --url` 在目标机直下）
- 经 Tailscale 触发 `kexec` 时，`nixos-anywhere` 会按原地址轮询重连并超时；安装环境无 Tailscale，直接转连公网或局域网 IP 端口 `22`
- SSH 提示 `Too many authentication failures` 时，从 `ssh-agent` 导出对应公钥到临时 `.pub` 文件并配合 `-o IdentitiesOnly=yes` 使用，不清空现有 `SSH_AUTH_SOCK`
- 网口亮但 SSH 不通时，先从路由器核对链路、邻居解析与 ICMP，再查串口或带外控制台日志，确认状态后再决定是否重试切换

## 小内存构建

内存 `≤ 2G` 且在安装环境远程构建时，`disko` 后检查 `/mnt` 为可写 Btrfs 且空间充足，挂临时 swapfile 并将 `nix-daemon` 的 `TMPDIR` 挪至磁盘（`/etc/systemd/system` 为只读，须写 `/run/systemd/system/`）

```bash
btrfs filesystem mkswapfile --size 4G /mnt/swapfile
chmod 0600 /mnt/swapfile && swapon /mnt/swapfile
mkdir -m 1777 /mnt/tmp
mkdir -p /run/systemd/system/nix-daemon.service.d
printf '[Service]\nEnvironment=TMPDIR=/mnt/tmp\n' > /run/systemd/system/nix-daemon.service.d/migration.conf
systemctl daemon-reload && systemctl restart nix-daemon.socket nix-daemon.service
swapon --show && systemctl show nix-daemon.service -p Environment
```

安装完成、构建退出后撤销 `migration.conf` 并重新加载重启 `nix-daemon`，`swapoff /mnt/swapfile && rm /mnt/swapfile`，最后仅用 `rmdir /mnt/tmp`（遇到非空目录先核实内容）

## 属主与访问

- 在 macOS 上手工通过 `tar` 管道传仅含 root 文件的归档时，发送端加 `--owner=0 --group=0` 或目标端以 root 用 `tar --no-same-owner` 解包，避免 Mac 的 `501:20` 属主破坏 `sshd` 的 `StrictModes`。多属主数据从源系统保留数值属主，对照目标 `/etc/passwd`、`/etc/group` 与服务声明恢复
- `--extra-files` 默认以 root 解包，目录属主正确后旧缓存文件仍可能只允许 root 写（参考 [sing-box.nix](../../../hosts/hk1box/sing-box.nix)：配置单独修属组、仅对服务独占缓存递归修属主、订阅 URL 只给 root）。以目标服务身份验证读写权限
- `DynamicUser` 配合 `StateDirectory` 时持久化 `/var/lib/private/<服务>`，由 systemd 管理映射，不要把宿主视角下的 `nobody` 写死为服务用户

## 引导与救援

- **extlinux**：按 `extlinux.conf` 所在目录核对 `LINUX`、`INITRD`、`FDT` 与 `APPEND init=` 指向本次安装的 eMMC store（命令见 [hk1box 手册](../../../hosts/hk1box/README.md)）
- **BIOS + GRUB**：确认 `/mnt/boot/grub/grub.cfg` 指向独立分区或 `/@boot` 且 `/mnt/boot/grub/i386-pc/normal.mod` 存在；若 `/boot` 留在易失 `@root` 内，首次开机后下一次回滚会进救援模式
- **GRUB 救援**：首次回滚若停在 `grub rescue>` 报 `/@root/boot/grub/i386-pc/normal.mod not found`，用 `ls (hd0,gpt2)/@old_roots/` 找到快照目录名，执行以下命令临时启动
  ```text
  set root=(hd0,gpt2)
  set prefix=(hd0,gpt2)/@old_roots/<快照>/boot/grub
  insmod normal
  normal
  ```
  在菜单按 `e` 将 `linux`、`initrd` 两行的 `/@root/boot/` 改为 `/@old_roots/<快照>/boot/` 后按 `F10` 启动。进系统后补建并挂载 `@boot`、部署修正配置，再执行 `NIXOS_INSTALL_BOOTLOADER=1 /run/current-system/bin/switch-to-configuration boot` 重装引导并重做两次启动验收
