# vps-cc

美国 KVM VPS（2 核、1.9G 内存、120G `/dev/vda`、BIOS、静态网络、MTU 1400、仅经 Tailscale 访问 SSH 端口 60223）。通用装机、日常更新与回滚流程见 [VPS 指南](../../../docs/user-guide/05-vps.md)，业务容器声明与维护见 [容器服务](../../../docs/user-guide/06-containers.md)

## 本机参数与密文位置

- 静态网络参数：`secrets` 仓库 `hosts/vps-cc/network.nix`（明文，求值期读取）
- 系统口令与服务机密：`secrets` 仓库 `sops/secrets/hosts/vps-cc.yaml`
- 网卡禁用 IPv6 RA（`accept_ra = 0`、`autoconf = 0`），避免自动地址抢占 UDP 回包源地址（原因见 `default.nix` 注释）

## 业务数据备份与恢复

```bash
# 重装前备份 /data/docker
mkdir -p ~/vps-cc-backup && chmod 700 ~/vps-cc-backup
ssh vps-cc 'tar -C /data -czf - docker' > ~/vps-cc-backup/data-docker.tgz

# 装好系统并完成首次 just deploy vps-cc 后恢复
ssh vps-cc 'tar -C /data -xzf -' < ~/vps-cc-backup/data-docker.tgz
just deploy vps-cc
```

也可在 `home-ops` 从 kopia 快照恢复：`task kopia:list` 选快照，执行 `task kopia:full SNAPSHOT_ID=<id>` 推回 `/data/docker`

## 本机 `--extra-files` 收集与两阶段安装

随装目录权限规则见 [VPS 指南](../../../docs/user-guide/05-vps.md)：

```bash
EXTRA=$(mktemp -d)
install -d -m 700 "$EXTRA/persist/var/lib/sops-nix" "$EXTRA/persist/var/lib/tailscale"
install -d -m 755 "$EXTRA/persist/etc/ssh"
install -m 600 <vps-cc 的 age 私钥文件> "$EXTRA/persist/var/lib/sops-nix/key.txt"
ssh vps-cc 'cat /var/lib/tailscale/tailscaled.state' > "$EXTRA/persist/var/lib/tailscale/tailscaled.state"
for k in ed25519 rsa; do
  ssh vps-cc "cat /etc/ssh/ssh_host_${k}_key" > "$EXTRA/persist/etc/ssh/ssh_host_${k}_key"
  ssh vps-cc "cat /etc/ssh/ssh_host_${k}_key.pub" > "$EXTRA/persist/etc/ssh/ssh_host_${k}_key.pub"
done
chmod 600 "$EXTRA"/persist/var/lib/tailscale/* "$EXTRA"/persist/etc/ssh/*_key
```

备好数据与 `$EXTRA` 后，在 `nix develop` 中执行两阶段安装：

1. 前置核对：运行 `tar -tzf ~/vps-cc-backup/data-docker.tgz` 确认备份可读，并确认 VNC 控制台可进（本机 `1.9G` 内存安装期需按 [migrate-impermanence](../../../.agents/skills/migrate-impermanence/SKILL.md) 先 `PHASES=disko` 后挂临时 `4G` Btrfs swapfile 与 `/run/systemd` `TMPDIR=/mnt/tmp`，BIOS 引导已通过 `disko.nix` 默认拆分 `@boot` 子卷）
2. 阶段一（端口 `60223`，带 `-c`）：
   ```bash
   KEXEC=$(just anywhere::kexec-cache x86_64 nixos-26.05)
   nixos-anywhere -f .#vps-cc --target-host root@vps-cc --build-on local --ssh-port 60223 \
     --kexec "$KEXEC" --kexec-extra-flags '-c' --phases kexec
   ```
3. 阶段一后核对（确认再抹盘，kexec 安装环境无 Tailscale 需连 `<公网IP>`）：`ssh -p 22 root@<公网IP>` 确认 BIOS、`/dev/vda` 与 `network.nix` 地址/MTU 一致
4. 阶段二（指向 `<公网IP>` 端口 `22`，装完删 `$EXTRA`）：
   ```bash
   nixos-anywhere -f .#vps-cc --target-host root@<公网IP> --build-on local --ssh-port 22 \
     --phases disko,install,reboot --extra-files "$EXTRA"
   rm -r "$EXTRA"
   ```

## 回滚与更新

- 本机已启用 `comin` 自动跟随 `main` 切换，依赖 `sops/secrets/comin.yaml` 解密渲染 `/run/secrets/rendered/nix-access-tokens.conf`；鉴权协议切换时的引导注意点见 [VPS 指南](../../../docs/user-guide/05-vps.md)
- `just deploy vps-cc` 默认按 `lib/deployNode.nix` 的 `remoteBuild = true` 在 VPS 本地构建并激活，30 秒内新 SSH 连不上自动回滚
- 彻底回滚到旧 Ubuntu：服务商控制台重装 Ubuntu 并加回 SSH 公钥，在 `home-ops` 检出迁移前提交 `9cdfe6ef^` 执行 `ansible/site-others.yml`，恢复 `/data/docker` 与 `/var/lib/tailscale/tailscaled.state` 后执行 `task compose:deploy:vps`
