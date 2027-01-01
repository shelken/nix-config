# hk1box

HK1 Box（Amlogic S905X3，4G 内存，千兆网口）单臂旁路由，运行 sing-box 透明代理与 Tailscale 子网路由，eMMC 已装 NixOS。`dts/meson-sm1-hk1box-vontar-x3.dts` 取自 [unifreq/linux-6.12.y](https://github.com/unifreq/linux-6.12.y) `d23ed3d1`（GPL-2.0+ OR MIT），未修改

## 引导入口

- 厂商 u-boot 经主线 u-boot（`usb0 → mmc0 → mmc1`）读 `extlinux/extlinux.conf` 启动 NixOS
- 装好 eMMC 后**拔掉 U 盘**才进 eMMC；eMMC 起不来时**插 U 盘**进试机镜像救援
- 厂商 env 缺 `start_autoscript` 时，插 U 盘并用牙签按住 AV 孔复位键通电，执行 `aml_autoscript` 写入 env（一次性动作）

## 订阅与 secrets

订阅 URL 是运行态文件 `/var/lib/sing-box-sub/url`，不进 secrets 仓库，由 Mac 推送并立即拉取（见 [singbox-config](../../modules/features/network/singbox-config/README.md)）：

```bash
singbox-config router --push hk1box
```

重装 eMMC 后该文件不存在，`sing-box-sub-update` 会失败，推送一次即恢复；`cfsm-agent` 凭据走共享 `sops/secrets/cfsm.yaml`，Tailscale OAuth 凭据独立存放在 `sops/secrets/hosts/hk1box.yaml`（仅绑定 `tag:router`，与 `tag:vps` 隔离）

## Tailscale 子网路由与透明代理共存

完整声明见 [default.nix](./default.nix)，跨站 `wg` / `ts` 切换流程与设计动因见 [跨站双路切换手册](../remote-transport.md)，本机关键取舍如下：

- **双入口原生 HA 与防环**：本机以 `tag:router` 身份通告 `192.168.6.0/24` 与 `192.168.69.0/24`，与集群内 `k8s-router` 同前缀组成双入口 HA；WG 模式关闭 `acceptRoutes`，TS 模式启用 `acceptRoutes` 并以 priority `5260` 保护规则防止 `table 52` 与 `k8s-router` 成环，同时仅在 TS 模式额外通告 3 个家庭 PodCIDR；本机离线时由 `k8s-router` 经 Multus IPv6 独立兜底回源
- **nftables fwmark 绕过**：保持 `networking.nftables.flushRuleset = false` 防止重载防火墙清空 `sing-box`（`auto_redirect`）自建表，通过独立表 `tailscale-singbox-bypass` 在 `mangle` 链将 `tailscaled` 出站流量叠加透明代理放行标记，避免探测与隧道包被代理劫持
- **固定 IPv6 后缀直连**：禁用 `eth0` 的 `tempAddress`，保持稳定 EUI-64 地址以匹配主路由放行的 Tailscale UDP 入站规则

## 救援 U 盘与 eMMC 备份

```bash
just gen-image hk1box-usb --builder hk1box
just mac::disks
# 刷写会覆盖整盘，包括已有的 eMMC 备份。核对型号、容量和分区后，将 diskN 换成当前盘号
just mac::flash ~/Downloads/hk1box-usb.img.zst diskN
```

插 U 盘（USB 2.0 口更稳）通电进试机镜像；若 MAC 不符改 `base.nix` 的 `networking.interfaces.eth0.macAddress`（不要改 `dts/`，u-boot 会覆写 `local-mac-address`）；启动失败接 TTL 串口（115200）排查。重装前备份 eMMC 前 108MiB 与硬件引导分区并 `scp` 回 Mac，eMMC 故障时插 U 盘 `dd` 写回即可：

```bash
E=$(readlink -f /dev/disk/by-path/platform-ffe07000.mmc)
dd if=$E of=/root/emmc-head-108M.img bs=1M count=108
for p in boot0 boot1; do [ -b ${E}$p ] && dd if=${E}$p of=/root/emmc-$p.img; done
```

## 装进 eMMC

`disk.nix` 的 `108–620MiB`（`/boot`）与 `1500MiB–100%`（`/`）按本机 `36MiB` 处出厂 MPT 偏移测定，用以避开 `reserved`、`env` 与 `misc` 等厂商保留区。不同批次同型号装机前应核对实机 MPT 偏移；存量设备调整分区表时使用 `sfdisk --wipe never --wipe-partitions never` 保留用户区前段数据，避免 `parted mklabel` 清理首尾扇区

在运行中的 U 盘系统直接走 `disko,install`（仅带 age 私钥 `$EXTRA/var/lib/sops-nix/key.txt`，权限 400）：

```bash
EXTRA=$(mktemp -d)
install -d -m 700 "$EXTRA/persist/var/lib/sops-nix"
install -m 400 hk1box-age.txt "$EXTRA/persist/var/lib/sops-nix/key.txt"
nixos-anywhere -f .#hk1box --target-host root@hk1box --build-on local \
  --phases disko,install --extra-files "$EXTRA"
ssh hk1box 'ls -l /mnt/persist/var/lib/sops-nix/key.txt'   # 装完先核对私钥已写入再断电
```

`--extra-files` 拿到空路径会静默跳过整棵目录，缺失时趁 `/mnt` 仍挂载建目录补传，复查后再断电：

```bash
ssh hk1box 'install -d -m 700 /mnt/persist/var/lib/sops-nix'
scp hk1box-age.txt hk1box:/mnt/persist/var/lib/sops-nix/key.txt
ssh hk1box 'chmod 400 /mnt/persist/var/lib/sops-nix/key.txt'
```

装完顺序：**断电 → 拔 U 盘 → 通电**。设备无 RTC，开机头几分钟墙钟与 `uptime` 可能异常，待 NTP 同步后恢复；首次开机还没有订阅 URL，在 Mac 上执行 `singbox-config router --push hk1box`

### 别在 U 盘系统上跑 deploy / nixos-rebuild

`hk1box-usb` 试机镜像是独立的精简系统（不含 eMMC 分区、sops、sing-box 与 cfsm-agent），仅用于救援与首次装机。若在 U 盘系统上强行执行 `just deploy hk1box`，会把带 eMMC `/boot` 配置的正式系统切到当前会话并因缺 age 私钥回滚。如误操作导致 eMMC 无法启动，在 U 盘系统挂载新根抢救：

```bash
ssh hk1box 'nixos-enter --root /mnt -c "/nix/var/nix/profiles/system/bin/switch-to-configuration boot"'
ssh hk1box 'grep -E "^DEFAULT|init=" /mnt/boot/extlinux/extlinux.conf'   # init 应指向 eMMC store
```

## 日常更新

本机已启用 `comin` 自动跟随 `main` 切换（延迟 `3600s`，等待 `yuuko-k8s` 预热 `niks3`），并通过系统代理经 `sing-box` 本机 `127.0.0.1:2080` 访问外网（不设直连回退，且 `sing-box` 与 `sing-box-sub-update` 不继承该代理，避免自回环）。`sing-box` 停服或首次装机未推送订阅时，`comin` 会暂停跟随，由内网手动推送兜底

**只在 eMMC 系统上 deploy**（先确认 `findmnt -no SOURCE /` 为 `/dev/mmcblk1p2`）：

```bash
just deploy hk1box
```

deploy-rs 30 秒内确认失败自动回滚；重启后无法联网时插 U 盘救援，或接串口在 extlinux 菜单选上一代
