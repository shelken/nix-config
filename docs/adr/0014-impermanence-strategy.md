# NixOS 易失根与持久化策略

日期 2026-12-29

随着 NixOS 服务器数量增加，根文件系统会逐步积累未声明的临时文件与手工改动，重装或故障排查时难以判断哪些状态真实必需。现在引入 `nix-community/impermanence` 底座模块，采用「Btrfs `@root` 空快照回滚 + `@persist` 持久层显式声明」策略，默认关闭且由主机按需启用，保证现网主机行为零变化

## 规则

- 易失根实现必须采用 `shelken.disko.layout = "btrfs"` 下的 `@root` 子卷空快照回滚，并在 initrd 阶段通过 `systemd` 服务 `btrfs-rollback` 完成
- 持久层必须使用独立子卷 `@persist` 挂载至 `/persist`，并设置 `neededForBoot = true`
- 启用 `shelken.impermanence.enable` 时，必须断言根文件系统为 `btrfs`、根设备可确定且持久层已标记 `neededForBoot = true`；当前 `nixpkgs` 已移除 scripted initrd 与 `boot.initrd.systemd.enable`，模块直接基于 systemd initrd 注册回滚服务
- 当 `config.fileSystems` 已独立挂载 `/var/log`（如 `btrfsRoot` 的 `@log`）时，不得再将 `/var/log` 重复加入 `environment.persistence`
- 旧根 `@old_roots` 清理必须采用混合保护策略：始终保留最新的 `oldRootsKeepCount` 份（默认 `10`），仅对超出份数的旧根判断清理；系统年份小于 `minValidYear`（默认 `2026`）时按数量截断，否则仅删除超过 `oldRootsMaxAgeDays` 天（默认 `14`）的旧根，且删除前必须递归移除嵌套子卷
- 启用 `shelken.impermanence.enable` 时，`sops.age.keyFile` 必须直接指向 `<rootDir>/var/lib/sops-nix/key.txt`，不得依赖激活期后的软链或 bind mount；未启用时保持 `/var/lib/sops-nix/key.txt`
- 业务模块持久化路径必须遵循「谁拥有状态谁声明」原则，在各功能模块内经 `options ? shelken.impermanence` 保护后写入 `shelken.impermanence.directories` 或 `files`；使用 `systemd` `DynamicUser` 与 `StateDirectory` 的服务必须声明 `/var/lib/private/<名>`，不得覆盖 `/var/lib/<名>` 软链
- 底座模块仅挂入 `flake.modules.nixos.server.imports`，不得无条件挂入 `core`，且默认值必须保持 `enable = false`

## 考虑过的替代方案

- 使用 `tmpfs` 作为根文件系统。内存受限的 VPS 与边缘节点难以承受临时写入膨胀，且重启后无法从 `@old_roots` 追溯上一次启动前的现场
- 使用 scripted initrd 回滚脚本。与现代 NixOS `boot.initrd.systemd` 生态脱节，且缺少清晰的 unit 依赖排序（`initrd-root-device.target` 到 `sysroot.mount`）
- 仅按时间清理 `@old_roots`。无 RTC 或 NTP 尚未同步的设备可能带着历史时间戳启动，导致新旧根被误判并误删
- 在早期阶段按数据类别拆出多个持久子卷（如 `@state`、`@cache`、`@k3s`）。过早增加分区与挂载复杂度，现阶段统一收拢到 `@persist` 更利于迁移与断言校验

## 后果

- 存量 `ext4` 主机切换易失根前必须重新分区为 `btrfs` 布局并提前向 `/persist` 写入开机即需状态（如 age 私钥与 SSH 主机密钥）
- `/var/lib/sops-nix/key.txt` 在开启易失根后由 `sops-nix` 直接从 `/persist` 读取，避免与 `impermanence` 文件持久化服务发生时序竞争
- SSH 主机密钥使用 `impermanence` 默认 `method = "auto"` 挂载，安装期预置到 `/persist/etc/ssh/` 后走 bind mount，未预置时退化为指向 `/persist` 的软链
- 当功能模块声明 `/var/lib/private/<名>` 时，底座通过 `systemd.tmpfiles.rules` 维持 `/var/lib/private` 与 `<rootDir>/var/lib/private` 的 `0700` 权限
