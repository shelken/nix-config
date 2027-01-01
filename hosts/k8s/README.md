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
ssh root@sakamoto-k8s cat /etc/rancher/k3s/k3s.yaml | sed 's#https://127.0.0.1:6443#https://192.168.6.90:6443#' > ~/.kube/home-ops.yaml && chmod 600 ~/.kube/home-ops.yaml
```

- 滚动部署：`just k8s::deploy [节点...]`（默认全部，agent 先、控制面最后，每台健康检查通过再继续；底层走 `just deploy <节点>`，使用 `rootDeploy` 直连 root 免密，节点本地构建，30 秒内确认失败自动回滚）
- k3s minor 升级：在 `k3s-node` 有意修改固定版本，先 `sakamoto-k8s` 后 worker
- 加节点：在 `secrets` 补 `hosts/<节点>/network.nix`；生成该节点 age 私钥并把公钥加入 `.sops.yaml` 的 `sops/secrets/nixos.yaml`（若为 worker 还须加入 `k8s.yaml`）规则并执行 `sops updatekeys`，推送后回到本仓 `just upp secrets` 并在 `hosts/default.nix` 注册（`nixos.sops` 已由 `nixos.server` 统一导入）
- Lima 节点的 Longhorn 数据盘：按上文「Lima 节点的 Longhorn 数据盘 label」建盘、写 label，再在 `shelken.lima` 声明 `additionalDisks`，并把挂载点写进 `shelken.k3s.dataMounts`

## 控制面扩缩与回退（1↔3）

Server 集合由 `vars/networking.nix` 的 `k3sServers` 唯一声明，首项负责 `cluster-init` 与 `etcd-s3` 上传（当前断言要求首项为 `sakamoto-k8s`）。NixOS 使用同一个 `k3s.service` 切换 `server`/`agent` 启动参数，无需操作 `k3s-agent.service`。不要并发增删多台，每次仅变更 1 台

- 通用前置与门槛命令
  - `secrets` 的 `sops/secrets/k8s.yaml` 须包含全部 `k3sServers` 节点（含 `sakamoto-k8s`）的 age 公钥，并已 `just upp secrets`
  - `systemReservedMemory` 按节点声明（`sakamoto-k8s` 为 `4500Mi`，其余两台为 `2048Mi`），`yuuko-k8s` 内存余量较紧须最后加入并观察水位
  - K3s 不自带 `etcdctl`（本仓亦未预装），在保留的健康 server 上以 root 使用 `etcd_3_7` 包提供的 `etcdctl` 检查以下三项，要求成员数量与身份符合预期、全部健康、存在 leader 且全部为投票成员（非 learner）
    ```bash
    D=/var/lib/rancher/k3s/server/tls/etcd
    ETCD_ARGS=(--endpoints=https://127.0.0.1:2379 --cacert="$D/server-ca.crt" --cert="$D/client.crt" --key="$D/client.key")
    etcdctl "${ETCD_ARGS[@]}" member list -w table
    etcdctl "${ETCD_ARGS[@]}" endpoint health --cluster
    etcdctl "${ETCD_ARGS[@]}" endpoint status --cluster -w table
    ```
  - 不要只看 `member list` 的 `started` 或 Kubernetes `Ready` 判断健康：已离线成员仍可能显示 `started`，新成员在提升为投票成员前会先处于 learner 状态
- `1 → 2 → 3` 扩容（先 `homelab-1`，后 `yuuko-k8s`）
  1. 对参与节点（`sakamoto-k8s`、`homelab-1`、`yuuko-k8s`）执行 `comin suspend` 并等待进行中的部署结束（避免 `buildDelay = 3600` 的原控制面仍为组播而无延迟的新节点先切到单播，Keepalived 2.4.3 会丢弃单/组播不匹配报文并产生双 MASTER，新节点 `--server` 指向 VIP 可能连到自身）
  2. 在 `vars/networking.nix` 的 `k3sServers` 追加 1 台目标节点（分支可先不合入 `main`）
  3. 在 `nix develop` 下**先部署既有 `server`**（`1 → 2` 时为 `sakamoto-k8s`，`2 → 3` 时为 `sakamoto-k8s` 与 `homelab-1`），确认原控制面独占 VIP 且 API 可用
  4. 再在 `nix develop` 下部署新节点（`just deploy <新节点>`），让其以 `BACKUP` 身份加入并接收既有 server 的单播通告
  5. 验收全部通过后再合入 `main`，在每台节点执行 `comin fetch` 并等待 `comin status` 的 `Builder` 显示目标 commit 且 `Evaluation succeeded` 后再执行 `comin resume`（否则会立即回放暂停前缓存的旧 commit，导致节点被误切回旧角色），再继续下一台
     - 在既有健康 server 上通过上述三项 `etcdctl` 门槛（确认新成员已从 learner 提升为投票成员）与节点 `Ready`
     - 新节点 `keepalived` 与既有 server 建立 unicast 对等连接且无双 MASTER，日志无 `etcd-s3` 上传报错
     - 远程 agent `vps-oc-arm` 可连通新节点 `:6443`
- `3 → 2 → 1` 回退（每次仅移除 1 台非首项 server，先移 `yuuko-k8s`）
  1. 对 3 台 k8s 节点执行 `comin suspend` 并等待进行中的部署结束，同时准备好从 `k3sServers` 移除目标节点的分支（暂不合入 `main`），先在目标节点执行 `just deploy <目标节点> --prep` 完成 `agent` 配置预构建
  2. 在保留的首台 server（`sakamoto-k8s`）执行 `k3s etcd-snapshot save --name pre-shrink`，确认输出包含 `Snapshot ... saved` 且 `k3s etcd-snapshot ls` 显示本次名称、时间与非零大小（锁定版本在底层保存失败时 CLI 仍可能返回退出码 0），并确认原 `/var/lib/rancher/k3s/server/token` 已单独备份；手动 CLI 不继承 systemd 的 `--config` 与 S3 `EnvironmentFile`，若需异地 S3 副本须显式传入 S3 参数并核对远端对象，任一项失败即停止回退
  3. 在保留的健康 server 上通过上述三项 `etcdctl` 门槛；注意 `3 → 2` 后双成员 etcd 的 quorum 仍为 2，直到 `2 → 1` 移除提交完成前**禁止重启任一 server**，否则失去 quorum
  4. 保持目标节点 `k3s` 在线，执行 `kubectl annotate node <节点> etcd.k3s.cattle.io/remove=true`，等待出现 `etcd.k3s.cattle.io/removed-node-name` 注解，并在**保留节点**用上述三项 `etcdctl` 命令确认目标成员已移除且其余成员健康、存在 leader
  5. 先停止目标节点的 `keepalived` 并确认 VIP 已由保留节点独占；再立即停止目标节点 `k3s`，备份并移走持久目录 `/var/lib/rancher/k3s/server`（经 `impermanence` 持久化在 `/persist/var/lib/rancher/k3s/server`），保留 `/var/lib/rancher/k3s/agent` 与 `/etc/rancher/node/password`
  6. 立即在 `nix develop` 下执行 `just deploy <目标节点>` 切回 `agent`（期间禁止启动旧 `server` 配置或触发重启，否则 K3s 会按 `--server` 重新加入 etcd）
  7. 常规降级**保留 Kubernetes `Node` 对象**（勿在容器仍在运行时直接 `kubectl delete node`，否则 PodGC 会强制删除 Pod 并重建重复实例，危害 2 实例 CNPG + 单副本 `longhorn-db` 卷）；清理旧角色标签与残留 etcd 注解（否则下次扩容后再执行 `remove=true` 会命中旧标记清理分支而跳过摘除）
     ```bash
     kubectl label node <节点> node-role.kubernetes.io/control-plane- node-role.kubernetes.io/etcd-
     kubectl annotate node <节点> etcd.k3s.cattle.io/removed-node-name- etcd.k3s.cattle.io/node-name- etcd.k3s.cattle.io/node-address- etcd.k3s.cattle.io/remove-
     ```
     若确实需要删除 `Node`，须先完成工作负载迁移、CNPG 主库切换与隔离、卷卸载和本地数据保护
  8. 在 `nix develop` 下同步部署其余 `k3sServers` 节点更新 `unicastPeers`，确认 VIP 稳定且仅由保留 server 持有
  9. 验收目标节点以纯 `agent` 身份 `Ready`、保留节点三项 `etcdctl` 检查通过，并重启一次目标节点确认不会恢复旧 etcd 身份；全部通过后合入 `main`，确认每台节点 `comin status` 的 `Builder` 已求值目标 commit 后再执行 `comin resume`
- 扩缩完成后同步 `home-ops` 的 `kube-prometheus-stack` `app/scrapeconfig.yaml` 中 `kube-etcd-nodes` 静态抓取目标（`:2381`）及对应 `kubernetes_node` 标签
