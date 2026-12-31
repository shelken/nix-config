---
name: migrate-impermanence
description: 将存量 NixOS 主机迁移为 Btrfs impermanence 的操作清单（含防坑与验收）
disable-model-invocation: true
---

# NixOS Btrfs impermanence 迁移

策略与规则见 `docs/adr/0014-impermanence-strategy.md`，通用脚本见 `just/anywhere.just` 与 `utils/script/just/anywhere-*.sh`，单机布局见对应 `hosts/<分类>/<节点>/README.md`

## 1. 前置检查

- 确认目标机不在未授权的蜂窝大流量路径上，若为同云 VPC 节点且含大体积本地卷，优先内网直传（临时单源 `nftables` 放行，传完即删）
- 启用 `comin` 的主机先保持切换 PR 为 Draft，并把改动分支推送至 `origin/testing-<host>`，避免重装后 `comin` 自动拉回 `main` 的 `ext4` 配置
- 确认回滚点与带外控制台可用（VPS 的 VNC、PVE 快照/克隆、Lima `no-autostart` + APFS 克隆、ARM 盒子的救援 U 盘）
- 在运行中的系统用 `just anywhere::extract-extra <host> <target> <空目录> [额外小目录...]` 提取随装状态
  - 默认只提取 `/etc/machine-id`、SSH 主机密钥、`environment.persistence.<persistDir>.files`、`k3s` 节点口令与 `tailscaled.state`
  - `shelken.impermanence.directories` 仅作白名单校验，不会自动全量打包；需要保留的小体积目录（如运行配置或面板缓存）需显式追加为尾部参数
  - 大体积业务数据单独备份并用 `tar -tzf` 或等效命令校验可读性
  - 在 macOS 上绕过 `nixos-anywhere --extra-files` 手工通过 `tar` 管道传文件时，必须加 `--owner=0 --group=0`，避免 `501:20` 属主破坏 `sshd` `StrictModes`

## 2. 切入安装环境

- 远端机房机器优先使用 `--remote-download`（或直接用 `utils/script/just/kexec-cache.sh --url` 得到的地址在目标机下载解压并执行 `kexec/run -c`），避免本机上行慢导致超时
- 经 Tailscale 触发 `kexec` 时，`nixos-anywhere` 会按原 `--target-host` 轮询重连并超时；`kexec` 环境无 Tailscale，直接转连公网或局域网 IP 端口 `22` 核验 `hostname=nixos-installer`
- 使用自定义 `dtb` 的 ARM 设备不得盲用通用 `aarch64` `kexec` 镜像，优先使用救援 U 盘，或在有 U 盘兜底时先做不抹盘的定制 `kexec` 验证
- 运行中的 SSH 提示 `Too many authentication failures` 时，从 `ssh-agent` 导出对应公钥到临时 `.pub` 文件并配合 `-o IdentitiesOnly=yes` 使用，不清空持久会话的 `SSH_AUTH_SOCK`

## 3. 分区、防 OOM 与安装

- 仅执行 `PHASES=disko` 完成分区与子卷挂载（`just anywhere::install` 通过 `PHASES` 环境变量控制阶段），确认 `/mnt`、`/mnt/persist`、`/mnt/nix`、`/mnt/var/log` 挂载正确
- `BIOS + GRUB` 主机必须将 `/boot` 置于独立分区或非易失子卷（`@boot`，`noatime`），实现见 `lib/btrfsLayout.nix` 与 `modules/features/system/disko.nix`；`impermanence.nix` 已带断言拦截
- 内存 `≤ 2G` 且在 `nixos-installer` 远程构建时，`disko` 后立刻启用临时 Btrfs swapfile 并将 `nix-daemon` 的 `TMPDIR` 挪至磁盘（`/etc/systemd/system` 为只读，须写 `/run/systemd/system/`）
  ```bash
  btrfs filesystem mkswapfile --size 4G /mnt/swapfile
  chmod 600 /mnt/swapfile && swapon /mnt/swapfile
  mkdir -p /mnt/tmp /run/systemd/system/nix-daemon.service.d
  printf '[Service]\nEnvironment=TMPDIR=/mnt/tmp\n' > /run/systemd/system/nix-daemon.service.d/tmp.conf
  systemctl daemon-reload && systemctl restart nix-daemon.socket nix-daemon.service
  ```
- 安装阶段使用 `PHASES=install`（先不自动 `reboot`），并按实际耗时调高命令超时
- 重启前必核验项
  - `/mnt/persist/var/lib/sops-nix/key.txt` 存在且为 `root:root`、`400` 或 `600`
  - `/mnt/persist/etc/ssh/ssh_host_*` 为 `root:root`，私钥 `600`
  - `/mnt/persist/etc/machine-id` 及主机特定状态文件存在
  - `BIOS + GRUB` 确认 `/mnt/boot/grub/grub.cfg` 指向 `/@boot` 且 `/mnt/boot/grub/i386-pc/normal.mod` 存在
  - `swapoff /mnt/swapfile && rm -rf /mnt/swapfile /mnt/tmp` 后再 `sync && reboot`

## 4. 故障救援速查

- `BIOS + GRUB` 首次回滚后若停在 `grub rescue>` 报 `/@root/boot/grub/i386-pc/normal.mod not found` → `ls (hd0,gpt2)/@old_roots/` 找到快照目录名，执行 `set prefix=(hd0,gpt2)/@old_roots/<快照>/boot/grub`、`set root=(hd0,gpt2)`、`insmod normal`、`normal`，在菜单按 `e` 把 `linux`/`initrd` 两行的 `/@root/boot/` 改为 `/@old_roots/<快照>/boot/` 后按 `F10` 启动；进系统后建 `@boot` 子卷拷入原 `/boot`、挂载并部署含 `subvol=@boot` 的配置，再执行 `NIXOS_INSTALL_BOOTLOADER=1 /run/current-system/bin/switch-to-configuration boot`

## 5. 验收与收尾

- 首次进入新系统后核对 `/`、`@boot`（若为 BIOS）、`/persist`、`/nix`、`/var/log` 挂载正确，`systemctl --failed` 为空
- 恢复业务数据并重启相关容器或服务，确认核心业务全健康
- 双重启验收：写入临时哨兵文件至 `/` 后 `reboot`，确认机器**无需带外控制台介入**自动上线、哨兵消失、业务与网络全部恢复
- 只读挂载 `subvolid=5` 检查最新 `@old_roots/<时间戳>`，确认无漏配的运行态文件（排查 `/var/*`、`/etc/*`、`/root/*`）
- 验收通过后将切换 PR 转为 Ready、CI 全绿合并、删除 `origin/testing-<host>`，更新追踪 Issue 勾选并把可复用踩坑补回本技能或 wiki
