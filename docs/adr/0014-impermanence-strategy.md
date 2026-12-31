# NixOS 易失根与持久化策略

日期 2026-12-29

引入 `nix-community/impermanence` 管理 NixOS 易失根与持久化状态，采用「Btrfs `@root` 空快照回滚 + 单一 `@persist` 持久层」，默认关闭并由主机按需启用

## 规则

- 易失根必须采用 Btrfs `@root` 空快照回滚，在 systemd initrd 阶段完成，不得依赖已移除的 scripted initrd
- 由 `impermanence` 接管的状态必须统一收拢至单一 `@persist` 子卷（`/persist`，`neededForBoot = true`），不再按业务类别增设新子卷；既有的 `@home`、`@nix`、`@log` 保持独立子卷挂载
- 旧根 `@old_roots` 清理必须保留保底份数并校验系统年份后再按天数淘汰，不得仅按时间删除
- 启用易失根时，`sops.age.keyFile` 必须直接指向持久层路径，不得经过 `impermanence` 挂载或软链
- 持久化路径必须遵循「谁拥有状态谁声明」，在各功能模块就近声明；使用 systemd `DynamicUser` 与 `StateDirectory` 的服务必须声明 `/var/lib/private/<名>`，不得覆盖 `/var/lib/<名>` 软链
- 声明选项模块必须挂入 `nixos.core` 供业务模块无条件声明，回滚与挂载实现必须仅挂入 `nixos.server` 且默认关闭
- BIOS + GRUB 引导的主机启用易失根时，必须将 `/boot` 置于独立分区或非易失子卷（`@boot`，仅 `noatime`），不得留在易失 `@root` 内
- 具体参数默认值、断言规则与实现见 `lib/btrfsLayout.nix`、`modules/features/system/impermanence.nix`、`modules/features/system/disko.nix` 与 `modules/features/secrets/sops.nix`

## 考虑过的替代方案

- `tmpfs` 根文件系统：小内存 VPS 难以承受临时写入膨胀，且重启后无法保留 `@old_roots` 现场
- scripted initrd：与现代 NixOS 启动单元依赖模型脱节，当前 `nixpkgs` 已移除相关开关
- 仅按时间清理 `@old_roots`：无 RTC 或 NTP 未同步设备带着旧时间启动时易误删
- 为业务状态额外拆分多个持久子卷（如 `@state`、`@cache`、`@k3s`）：增加分区与迁移复杂度，收益低于统一收拢至 `@persist`

## 后果

- 存量 `ext4` 主机启用前必须重分区并预置开机即需状态（如 age 私钥、SSH 主机密钥）
- 首次从已有 `/etc/machine-id` 或 `/etc/ssh/ssh_host_*` 的系统切入时，热切换会触发挂载冲突，必须使用 `--boot` 写入下次启动配置后重启
- 小内存（`≤ 2G`）主机在 `nixos-installer` 远程构建时，需在 `disko` 后先挂载临时 Btrfs swapfile 并将 `nix-daemon` 的 `TMPDIR` 挪至磁盘，避免 RAM tmpfs 耗尽活锁
