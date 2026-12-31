# 迁移特殊场景

## 宿主与数据盘

- **Lima**：确认宿主、实例路径和实际磁盘文件。先用 `df` 与 `realpath` 核对实例目录和 `~/.lima/_disks` 是否位于同一文件系统；`~/.lima/_disks` 软链指向外置盘时，跨卷 `cp -c` 会静默退回物理复制并占满内置盘，需在各自所在卷内调用同卷克隆（如 `clonefile(2)`）并核对可用空间未骤降。先防止自动拉起，停机后克隆系统盘、EFI 状态与实例配置，记录原软链。按节点手册隔离 Longhorn 附加盘；首次启动业务前恢复声明配置和盘位，确认挂载后恢复自动启动。克隆与源盘共用介质，宿主盘故障时需另有副本
- **PVE**：把 VM 配置中的槽位、卷 ID、来宾稳定路径和挂载点对应起来。保留旧盘时先确认新盘可独立引导。迁移稀疏文件使用支持 `--sparse` 的归档方式。旧盘清理前核对所有 VM、容器和快照引用、打开计数、当前引导顺序及业务健康。`qm disk unlink` 对 `unusedN` 会直接物理删除。LVM thin 按池实际用量变化报告回收空间
- **厂商 eMMC**：按 [HK1 Box 救援与备份](../../../hosts/hk1box/README.md) 核对实机 MPT、环境区与分区边界，备份引导区和硬件启动分区，验证救援 U 盘。引导区副本只覆盖引导数据。核对销毁脚本的实际写入范围，出现重叠时停在抹盘前

## 切换与连接

- [kexec 入口](../../../utils/script/just/anywhere-kexec.sh) 优先使用主机的 `system.build.kexecBoot`。依赖定制设备树的设备先验证无损切入与返回，再安排重装。通用镜像可在远端带宽更合适时追加 `--remote-download`
- 经 Tailscale 切入后，安装环境使用直连地址。保留原系统的 `known_hosts`，临时主机密钥仅用于已核实身份的安装会话。出现 `Too many authentication failures` 时用 `IdentitiesOnly=yes` 指定对应公钥，保留现有 agent 会话
- 网口亮但 SSH 不通时，先从路由器核对链路、邻居解析和 ICMP，再查控制台与内核日志。区分物理链路恢复、PHY 挂接失败和系统仍在启动。安装环境失联时先恢复可观测性，避免重复发起切换

## 小内存构建

内存不超过 2 GiB 且在安装环境远程构建时，分区后检查 `/mnt` 是可写 Btrfs、可用空间足够，以下临时路径均未占用。仅在安装环境执行，逐条检查退出状态

```bash
btrfs filesystem mkswapfile --size 4G /mnt/swapfile
chmod 0600 /mnt/swapfile
swapon /mnt/swapfile
mkdir -m 1777 /mnt/tmp
mkdir -p /run/systemd/system/nix-daemon.service.d
printf '[Service]\nEnvironment=TMPDIR=/mnt/tmp\n' > /run/systemd/system/nix-daemon.service.d/migration.conf
systemctl daemon-reload
systemctl restart nix-daemon.socket nix-daemon.service
swapon --show
systemctl show nix-daemon.service -p Environment
```

确认 swap 已启用且 daemon 使用磁盘临时目录。安装完成、构建进程退出后撤销本次 drop-in，重新加载并重启 daemon。`swapoff /mnt/swapfile` 成功后再删除该文件。仅用 `rmdir /mnt/tmp` 清空目录项，遇到非空目录先核实内容

## 属主与访问

- Mac 中转目录的 UID/GID 属于 Mac。手工传输仅含 root 文件的归档时，在目标端以 root 使用 `tar --no-same-owner` 解包。多属主数据从源系统保留数值映射，依据目标 `/etc/passwd`、`/etc/group` 和服务声明逐项恢复
- 服务目录和内部文件分别检查。目录属主正确后，旧缓存仍可能只允许 root 写入。订阅内容不变时更新器可能跳过替换。参考 [sing-box 规则](../../../hosts/hk1box/sing-box.nix)：配置单独修属组，递归范围限于服务独占缓存，订阅 URL 只给 root。以服务身份验证实际读写权限
- `DynamicUser` 配合 `StateDirectory` 时持久化 `/var/lib/private/<服务>`，由 systemd 管理映射。启动后检查服务是否能访问状态，避免将宿主视角下的 `nobody` 写死为服务用户

## 引导与救援

- **UEFI**：核对 ESP 确实挂在目标 `/boot`、引导文件和固件启动入口对应本次安装。**extlinux**：按 `extlinux.conf` 所在目录解析相对路径，核对 `LINUX`、`INITRD`、`FDT` 与 `APPEND init=`
- **BIOS + GRUB**：`/boot` 必须在独立分区或 `@boot`。检查 `grub.cfg` 中的实际路径及 `grub/i386-pc/normal.mod`。若 `/boot` 跟随 `@root`，首次开机成功后仍可能在下一次回滚进入救援模式
- **GRUB 救援**：用 `ls` 找到实际磁盘、分区和含 `normal.mod` 的旧根。令 `root` 指向该分区，`prefix` 指向该旧根的 `boot/grub`，执行 `insmod normal`、`normal`。在菜单按 `e` 将内核和 initrd 的旧 `/@root/boot/` 前缀换成对应的 `/@old_roots/<目录>/boot/`，按 F10 临时启动。恢复持久 `/boot` 挂载及修正后的配置，重装引导后重新做两次启动验收
