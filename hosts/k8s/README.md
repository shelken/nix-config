# k8s 节点：重装与日常手册

k3s 集群三台节点：Lima 控制面 `sakamoto-k8s`、Lima worker `yuuko-k8s`、PVE GPU worker `homelab-1`。节点配置（NixOS + `services.k3s`，基线以 `home-ops` 原 Ansible 渲染结果为准）由本仓库声明，集群工作负载由 `home-ops` Flux 管理。**重装节点必须本人在场，每个阶段确认后再继续**

## 组成与跨仓约束

- `self.modules.nixos.k8s` / `self.modules.nixos.lima-guest` / `<节点>/default.nix`：三台共有角色与 Lima guest 模块（见 `modules/profiles/k8s.nix`、`modules/features/homelab/k8s-network.nix`、`modules/features/homelab/lima-guest.nix`）加单机声明（`nixos.sops` 由 `nixos.server` 统一导入）；`homelab-1` 另含 OpenWrt 构建器（见 [openwrt](../../modules/features/network/openwrt/README.md)）与固定 6.12 内核的 vGPU（见 [k3s-nvidia-vgpu](../../modules/features/homelab/k3s-nvidia-vgpu/README.md)）
- 私有 `secrets`：`hosts/<节点>/network.nix`（明文 MAC）、共享 `sops/secrets/k8s.yaml`（`k3s-token`）、`sakamoto-k8s` 独有 `sops/secrets/hosts/sakamoto-k8s.yaml`（`etcd-s3` 凭证）与 `homelab-1` 独有 `sops/secrets/hosts/homelab-1.yaml`（`nvidia-client-token`）
- **跨仓约束**：`modules/features/homelab/k3s-node/registries.yaml` 的外部镜像源端点与 `home-ops` 的 Gatus CI 探测清单一一对应，修改端点时须同步检查两边
- **首次启用 `lima-host` 约束**：宿主的 `~/.lima/_disks` 未设 `force` 以防覆盖数据盘，仅在设置了 `shelken.limaHost.externalDisk` 且宿主已存在旧 `~/.lima/_disks` 时（如 `sakamoto`，未设该项的 `yuuko` 不受影响），首次部署前须先手动移走旧目录

## 重装要带过去的状态

| 状态                        | 节点                         | 目标路径                                            | 怎么带                                        |
| --------------------------- | ---------------------------- | --------------------------------------------------- | --------------------------------------------- |
| age 私钥                    | 全部                         | `/persist/var/lib/sops-nix/key.txt`                 | `anywhere::install` 自动从 `age.yaml` 注入    |
| SSH 主机密钥与节点口令      | 全部                         | `/etc/ssh/ssh_host_*`、`/etc/rancher/node/password` | `--extra-files`（缺口令会被集群拒绝加入）     |
| etcd、CA、加密密钥          | `sakamoto-k8s`               | `/var/lib/rancher/k3s/server`                       | `--extra-files`                               |
| Longhorn / OpenEBS 本地数据 | `sakamoto-k8s` / `homelab-1` | `/mnt/lima-longhorn`、`/var/mnt/local-hostpath`     | Lima 附加盘不触碰；PVE 同盘须经外部临时卷中转 |

`homelab-1` 的 `/mnt/lima-longhorn` 与 `/var/mnt/local-hostpath` 与系统同盘，会被 disko 抹掉：装机前须用 GNU `tar --sparse` 打包至 PVE 外部临时卷中转（不得塞进 `--extra-files`），重装后先从临时卷恢复并核对本地数据完整，再执行 `kubectl uncordon <节点>`

## Lima 节点的 Longhorn 数据盘 label

Lima 节点的数据盘按文件系统 label `lima-longhorn`（对应 Lima 附加盘默认命名 `lima-<盘名>`）挂载，不用设备名或 UUID（`homelab-1` 为 PVE 同盘分区，由 disko 管理）。设备名会随实例重建变化，UUID 换盘后要回写配置，label 由建盘与格式化流程保证，重建后配置不用改

- 首次建盘（宿主上）：`limactl disk create longhorn --size 100G`
- 首次格式化（先用 `lsblk` 确认未挂载的空盘）：`mkfs.ext4 -L lima-longhorn <设备>`
- 换盘后：`mkfs.ext4 -L lima-longhorn <设备>`，再执行 `just deploy <节点>`
- 已有数据的盘只补 label：`e2label <设备> lima-longhorn && udevadm trigger --subsystem-match=block`，不要重做格式化

部署前先用 `lsblk -o NAME,LABEL,MOUNTPOINT` 与 `ls -l /dev/disk/by-label/lima-longhorn` 确认盘已挂载且 label 符号链接存在。label 缺失时盘挂不上，k3s 被 `RequiresMountsFor` 拦住不启动，节点能开机但不加入集群。若线上节点首次将 `/etc/fstab` 挂载源从 UUID 改为 label，`switch-to-configuration` 会判定设备变更并重启 `.mount` 单元（级联停止 k3s 并卸载正在被 Longhorn 占用的盘）；此时不要在线 `switch`，改用 `just deploy <节点> --boot` 写入下次启动配置后，再按「整集群关机与开机」流程 `limactl stop` → `limactl start` 生效

## 重装一台节点

1. **drain**：`kubectl drain <节点> --ignore-daemonsets --delete-emptydir-data`（控制面重装前确认 Flux 无进行中变更）
2. **回滚点**：
   - Lima：先在宿主 `touch ~/.lima/<节点>/no-autostart` 再停机（防止自启动 agent 或卷挂载拉起虚拟机），用 `cp -c`（APFS 克隆）备份 `vz` 实例目录的 `disk`、`vz-efi`、`vz-identifier`、`cidata.iso`、`cloud-config.yaml`，用 `cp -P` 保留 `lima.yaml` 软链（`sakamoto-k8s` 另含 `~/.lima/_disks/longhorn/datadisk`），备份完成后重新 `limactl start --tty=false <节点>`
   - PVE：必须先 `qm shutdown <vmid>` 再 `qm snapshot <vmid> <名字>` 后启动；运行中快照冻结文件系统会与同盘 Longhorn 副本死锁
3. **准备随装目录** `$EXTRA`（权限规则见 [VPS 指南](../../docs/user-guide/05-vps.md)；`/var/lib/sops-nix/key.txt` 会由 `anywhere::install` 自动从 `age.yaml` 注入），推荐用 `just anywhere::extract-extra` 按声明的持久化白名单提取并自动过滤旧机未受管残留密钥，再执行两阶段安装（在 `nix develop` 中运行，不手写 nixos-anywhere 参数）：
   ```bash
   EXTRA=$(mktemp -d)
   just anywhere::extract-extra <节点> <节点 IP> "$EXTRA"
   just anywhere::kexec <节点> <节点 IP>           # 阶段一：不碰磁盘，卡重连 Ctrl-C，核对 lsblk 与 MAC
   just anywhere::install <节点> <节点 IP> "$EXTRA"
   rm -r "$EXTRA"
   ```
4. **验证并首推**：Lima 节点换上新 `lima.yaml`（宿主 `socket_vmnet` 须先就绪）；核对 `nixos-version`、`eth0`/`eth1`/`eth1.50` 与 `kubectl get node`；立刻执行一次不改配置的 `just deploy <节点>` 建立 deploy-rs 激活器
5. **收尾**：`homelab-1` 先从外部临时卷恢复本地数据并核对完整，再执行 `kubectl uncordon <节点>` 并确认 Longhorn 副本重建；Lima 节点 `rm ~/.lima/<节点>/no-autostart`

### comin 节点防回退时序

- 重装完成前，切换 PR 保持 Draft，避免合入 `main` 后提前触发其他节点或旧系统自动部署
- 进入 `kexec`（旧系统 `comin` 已停）后、新系统首启前，将分支推送至 `origin/testing-<节点>`，防止新系统首启后跟随旧 `main` 回退
- 切换 PR 合入 `main` 后删除临时分支 `origin/testing-<节点>`
- 手动触发 `comin fetch` 为异步操作，重启前须等待 `comin status` 完成，或改在重启后执行

### 控制面额外要点

- 打包 `/var/lib/rancher/k3s/server` 前必须**不带数据盘**启动原系统：`limactl stop` 后把 `~/.lima/sakamoto-k8s/lima.yaml` 临时换成去掉 `additionalDisks` 的普通文件再启动打包，完成后删普通文件并 `just deploy sakamoto` 恢复软链
- 装机期间 disko 绝不能看到 Longhorn 数据盘，装完换回声明的 `lima.yaml` 后再挂载；k3s server 不支持降级
- etcd 定时快照自动上传至 `rustfs.int.ooooo.space` 的 `k3s-etcd` bucket；因启用 `secrets-encryption`，灾难恢复快照时必须沿用原 `/var/lib/rancher/k3s/server/token`

## 更新 Lima 实例与宿主 `socket_vmnet`

`~/.lima/<节点>/lima.yaml` 为只读 Nix store 软链，改 `modules/features/homelab/lima-guest.nix` 或 `shelken.lima.*` 后在宿主生效并重启实例：

```bash
just deploy <宿主>
ssh <宿主> 'limactl stop <节点>'                 # 失败再 --force 并 limactl disk unlock longhorn
ssh <宿主> 'limactl start --tty=false <节点>'
```

- 重建 `~/.lima` 或换宿主后需将新的 `~/.lima/_config/user.pub` 写入 `vars.limaUserKeys` 并 `just deploy <节点>`
- 桥接 socket `/var/run/socket_vmnet.bridged.<网卡>` 由宿主 `lima-host` launchd 提供（网卡名在 `vars/default.nix` 的 `socketVmnet.interface`），须先让宿主 darwin 生效再启动 Lima 实例

## 整集群关机与开机

顺序：PVE worker → Lima worker → 控制面（开机反序）。直接 `qm shutdown` / `limactl stop`，**不要先停 k3s、不强停、不 drain**：先停 k3s 再断电会在卷挂载期间杀掉 Longhorn 引擎导致脏盘（2026-08-01 事故）

## kubeconfig 与日常更新

控制面重建且 CA 变化时重导 kubeconfig：

```bash
ssh root@sakamoto-k8s cat /etc/rancher/k3s/k3s.yaml | sed 's#https://127.0.0.1:6443#https://192.168.6.80:6443#' > ~/.kube/home-ops.yaml && chmod 600 ~/.kube/home-ops.yaml
```

- 滚动部署：`just k8s::deploy [节点...]`（默认全部，agent 先、控制面最后，每台健康检查通过再继续；底层走 `just deploy <节点>`，使用 `rootDeploy` 直连 root 免密，节点本地构建，30 秒内确认失败自动回滚）
- k3s minor 升级：在 `k3s-node` 有意修改固定版本，先 `sakamoto-k8s` 后 worker
- 加节点：在 `secrets` 补 `hosts/<节点>/network.nix`；生成该节点 age 私钥并把公钥加入 `.sops.yaml` 的 `sops/secrets/nixos.yaml`（若为 worker 还须加入 `k8s.yaml`）规则并执行 `sops updatekeys`，推送后回到本仓 `just upp secrets` 并在 `hosts/default.nix` 注册（`nixos.sops` 已由 `nixos.server` 统一导入）
- Lima 节点的 Longhorn 数据盘：按上文「Lima 节点的 Longhorn 数据盘 label」建盘、写 label，再在 `shelken.lima` 声明 `additionalDisks`，并把挂载点写进 `shelken.k3s.dataMounts`

## 控制面扩缩与回退（1↔3）

Server 集合由 `vars/networking.nix` 的 `k3sServers` 唯一声明，首项负责 `cluster-init` 与 `etcd-s3` 上传（当前断言要求首项为 `sakamoto-k8s`）。不要并发增删多台，每次仅变更 1 台

- 扩容前置
  - `secrets` 的 `sops/secrets/k8s.yaml` 须包含全部 `k3sServers` 节点（含 `sakamoto-k8s`）的 age 公钥，并已 `just upp secrets`
  - `systemReservedMemory` 按节点声明（`sakamoto-k8s` 为 `4500Mi`，其余两台为 `2048Mi`），`yuuko-k8s` 内存余量较紧须最后加入并观察水位
  - `sakamoto-k8s` 的 `comin` 配置了 `buildDelay = 3600`，每次变更 `k3sServers` 后须在 `nix develop` 下手动 `just deploy sakamoto-k8s`，避免 `keepalived` 的 `unicastPeers` 短暂不一致
- `1 → 2 → 3` 扩容（先 `homelab-1`，后 `yuuko-k8s`）
  1. 在 `vars/networking.nix` 的 `k3sServers` 追加 1 台目标节点并合入 `main`
  2. 在 `nix develop` 下执行 `just deploy <新节点>` 并同步 `just deploy` 其余 `k3sServers` 节点（含 `sakamoto-k8s`）
  3. 验收全部通过后再加下一台
     - 使用 `/var/lib/rancher/k3s/server/tls/etcd/` 证书执行 `etcdctl member list` 确认成员健康，节点 `Ready`
     - 新节点 `keepalived` 与既有 server 建立 unicast 对等连接，日志无 `etcd-s3` 上传报错
     - 远程 agent `vps-oc-arm` 可连通新节点 `:6443`
- `3 → 2 → 1` 回退（每次仅移除 1 台非首项 server，先移 `yuuko-k8s`）
  1. 在健康控制面确认 etcd quorum 正常并执行 `k3s etcd-snapshot save --name pre-shrink`
  2. 保持目标节点 `k3s` 在线，执行 `kubectl annotate node <节点> etcd.k3s.cattle.io/remove=true`，等待其从 `etcdctl member list` 移除（不可先停 `k3s`，否则内置移除控制器可能无法处理）
  3. 停止目标节点 `k3s`，备份并移走持久目录 `/var/lib/rancher/k3s/server`（经 `impermanence` 挂载自 `/persist/var/lib/rancher/k3s/server`，否则降级或重启会保留旧 etcd 身份）
  4. 按需执行 `kubectl delete node <节点>` 清理 `control-plane`/`etcd` 角色标签（涉及 Longhorn 本地数据时先核对副本与挂载状态）
  5. 从 `vars/networking.nix` 的 `k3sServers` 删除该节点并合入 `main`，在 `nix develop` 下部署该节点（切回 `agent`）并同步部署其余 `k3sServers` 节点以更新 `unicastPeers`
  6. 验收节点以纯 `agent` 身份 `Ready`、etcd 成员数正确，并重启一次目标节点确认不会恢复旧 etcd 身份
- 扩缩完成后同步 `home-ops` 的 `kube-prometheus-stack` `app/scrapeconfig.yaml` 中 `kube-etcd-nodes` 静态抓取目标（`:2381`）
