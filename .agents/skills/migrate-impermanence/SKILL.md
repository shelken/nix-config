---
name: migrate-impermanence
description: 逐台迁移存量 NixOS 主机到 Btrfs 易失根，验证重启回滚、持久化和业务恢复
disable-model-invocation: true
---

# 迁移存量 NixOS 主机

策略与静态断言见 [ADR 0014](../../../docs/adr/0014-impermanence-strategy.md)，脚本入口见 [anywhere.just](../../../just/anywhere.just)，单机细节见对应主机 README。一次只迁移一台；接手未完成迁移时，从第一个未通过的检查继续，安装失败且挂载未坏时只重试安装

破坏性动作（`kexec`、抹盘 `disko`、重启、删除备份或旧盘、合并 PR）执行前逐项确认；出现身份、盘位或备份不一致立即停步。用户亲自操作时，每次只给当前一步的命令并标明执行机器，验收后再继续

## 1. 前置准备与备份

- 核对目标主机配置与主机 README，记录旧系统 SSH 主机公钥指纹、盘位稳定标识与业务基线探测结果；确认不在未授权的蜂窝大流量路径上，回退介质与带外控制台可用且独立于待擦除磁盘
- K3s 节点先按 [节点重装手册](../../../hosts/k8s/README.md) 完成 drain、停机回滚点与本地卷盘点；Lima、PVE、ARM 盒子与 BIOS 机型先按需查 [特殊场景](scenarios.md)
- 启用 `comin` 的主机保持切换 PR 为 Draft，旧系统未退出前保持原分支
- 停止相关写入（或取应用一致快照）后，在仓库根提取随装文件（`HOST` 为 flake 主机名，`SOURCE` 为旧机 SSH 目标，`RAW` 为受保护父目录下的空目录）
  ```bash
  just anywhere::extract-extra "$HOST" "$SOURCE" "$RAW"
  ```
  默认清单见 [提取脚本](../../../utils/script/just/anywhere-extract-extra.sh)；`shelken.impermanence.directories` 仅作白名单校验，不会自动打包，需要保留的小目录（如运行配置、服务状态）显式追加为尾部参数。仅离线预检或排查白名单时才用 `utils/script/just/anywhere-install.sh --stage-only "$STAGED" "$HOST" "$RAW"`
- 大体积业务卷单独备份（同云 VPC 优先内网直传，临时单源 `nftables` 放行，传完即删），用 `tar -tzf` 或等效命令校验可读性与文件数

## 2. 切入安装环境

```bash
just anywhere::kexec "$HOST" "$SOURCE"
```

- 远端机房、自定义 `dtb` 与 SSH 重连异常见 [切换与连接](scenarios.md#切换与连接)
- 切换完成后直连安装环境地址 `TARGET`，一次核对目标盘未挂载及盘位标识（`anywhere::install` 会自动再验 `hostname=nixos-installer`）
  ```bash
  lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS && ls -l /dev/disk/by-id /dev/disk/by-path 2>/dev/null
  ```
- 启用 `comin` 的主机，在旧系统退出后、新系统首次启动前，将验收提交推到 `origin/testing-<host>`，避免首启后自动拉回 `main` 的旧配置

## 3. 分区与安装

- 对照 disko 配置核对销毁范围与保留区，确认目标盘与回退点后仅执行分区
  ```bash
  PHASES=disko just anywhere::install "$HOST" "$TARGET" "$RAW"
  ```
- 用 `findmnt -R /mnt` 确认 `/mnt`、`/mnt/boot`、`/mnt/persist`、`/mnt/nix`、`/mnt/home`、`/mnt/var/log` 与独立盘挂载正确；内存 `≤ 2G` 且在安装环境远程构建时，先做 [小内存构建](scenarios.md#小内存构建)
- 执行安装（先不自动重启；`anywhere::install` 自动注入 age 私钥并重定位持久化文件）
  ```bash
  PHASES=install just anywhere::install "$HOST" "$TARGET" "$RAW"
  ```
- 重启前逐项核验
  - `/mnt/persist/var/lib/sops-nix/key.txt` 为 `root:root`，模式 `0400` 或 `0600`
  - `/mnt/persist/etc/ssh/ssh_host_*` 为 `root:root`，私钥 `0600`
  - `/mnt/persist/etc/machine-id` 及额外随装状态均已落盘；非 root 服务访问状态目录按 [属主与访问](scenarios.md#属主与访问) 排查
  - 定制引导（`extlinux` 或首次 `BIOS + GRUB`）按 [引导与救援](scenarios.md#引导与救援) 核对引导配置
  - 若启用了临时 swap 和构建目录，按 [小内存构建](scenarios.md#小内存构建) 完整撤销后执行 `sync`

## 4. 两次启动验收

1. **首次启动**：普通重启，用原 SSH 主机公钥严格校验连接。确认挂载、`systemctl --failed` 为空与 `btrfs device stats /` 无错误；恢复大卷业务数据并核对属主与文件数，复测迁移前业务请求。K3s 节点确认数据和挂载完整后再 `kubectl uncordon` 并核对 Longhorn 副本
2. **回滚验证**：记录当前根子卷 ID 并写入双哨兵，重启后确认机器自主上线、根哨兵消失、持久层哨兵保留且业务恢复，验证完毕清理 `/persist/.persist-sentinel`
   ```bash
   btrfs inspect-internal rootid /
   echo ok | tee /rollback-sentinel /persist/.persist-sentinel && sync && reboot
   ```
3. **旧根审计**：只读挂载系统盘 `subvolid=5`，按重启前记录的根子卷 ID 定位 `@old_roots` 中的旧根（无 RTC 设备目录时间与排序可能失真），排查 `/etc`、`/var`、`/root` 及业务路径。区分零字节挂载占位、可重建缓存和遗漏状态；有遗漏先保留旧根，在所属模块补声明并重新验证

## 5. 收尾

- 验收通过后将切换 PR 转为 Ready，CI 通过并合并到 `main` 后，删除仍指向已验收 SHA 的 `origin/testing-<host>`
- `comin fetch` 异步返回，用 `comin status` 分别核对 Builder 跟踪分支与 Deployer 已生效提交；有延迟构建时等 `main` 切换成功后复查服务
- 撤销临时 `nftables` 放行与挂载，恢复原自启动策略；列出备份、旧盘、中转文件与工作区的位置和占用，逐项确认后删除并验证结果
- 公开 Issue 只写脱敏结果，单机完成只勾选对应项；可复用的新坑顺手补回本技能或对应主机 README
