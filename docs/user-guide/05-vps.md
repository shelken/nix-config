# VPS：接管与部署

把一台装着任意 Linux 的 VPS 换成 NixOS 并交给 `deploy-rs` 远程管理。`vps-cc` 切换实录见 [hosts/vps/vps-cc/README.md](../../hosts/vps/vps-cc/README.md)，密钥分层原因见 [ADR 0011](../adr/0011-secret-source-by-consumer.md)

## 加一台新 VPS

### 1. 核对目标机信息

在旧系统执行并记录：

```bash
ls /sys/firmware/efi        # 存在为 uefi，否则为 bios
lsblk -o NAME,SIZE,TYPE     # 系统盘（virtio 多为 /dev/vda）
ip -br a; ip r; ip -6 r     # 网卡名、IP、前缀、网关
ip link show <网卡>         # MTU
```

### 2. 在 `secrets` 仓库准备网络与密钥

1. 新增 `hosts/<主机>/network.nix`（明文网络参数，格式见 `vps-cc`）
2. 执行 `age-keygen -pq` 生成主机密钥，将私钥写入 `secrets.nix/sops/secrets/age.yaml`（以 `<主机>` 为键，供 `just deploy` 与 `just anywhere::install` 自动下发）并备份至 1Password
3. 将新机 age 公钥加入 `.sops.yaml` 的 `sops/secrets/nixos.yaml`（解密 `nixos/root-password-hash`）与 `sops/secrets/tailscale.yaml`（自动加入 tailnet）规则，并分别执行 `sops updatekeys sops/secrets/nixos.yaml` 与 `sops updatekeys sops/secrets/tailscale.yaml`；若该机有独立机密，另添加 `sops/secrets/hosts/<主机>\.yaml$`（接收方写管理员公钥与主机公钥）并新建密文；若导入 `comin` 自动部署，还须加入 `sops/secrets/comin.yaml` 接收方并执行 `sops updatekeys sops/secrets/comin.yaml`（用于解密渲染 `/run/secrets/rendered/nix-access-tokens.conf`）
4. 推送 `secrets` 后回到本仓库执行 `just upp secrets`

### 3. 写主机配置并注册

1. 新增主机配置并导入 `self.modules.nixos.vps` 主角色，再声明该机专属配置（可参考 [hosts/vps/vps-cc/](../../hosts/vps/vps-cc/) 或 [hosts/vps/vps-oc/amd-jp.nix](../../hosts/vps/vps-oc/amd-jp.nix)）；使用 [disko.nix](../../modules/features/system/disko.nix) 时勿重复声明 `fileSystems`/`swapDevices`，资源受限机型走镜像装机见 [hosts/vps/vps-oc/README.md](../../hosts/vps/vps-oc/README.md)
2. 在 [hosts/default.nix](../../hosts/default.nix) 登记新主机，在 `~/.ssh/specific` 添加同名 SSH 别名（地址与端口）
3. 执行 `git add hosts/vps/<主机>` 并验证构建：

   ```bash
   nix build .#nixosConfigurations.<主机>.config.system.build.toplevel
   ```

## 装机

### 准备随装目录（First-boot State）

走 `just anywhere::install` 时，主机 age 私钥（`/var/lib/sops-nix/key.txt`）会自动从 `secrets.nix/sops/secrets/age.yaml` 注入，新装机无需手动准备 `$EXTRA`。仅在重装需保留旧身份或直接手调 `nixos-anywhere` 时准备临时目录 `$EXTRA`（业务数据装好后再恢复）。目录权限会经 `tar -p` 覆盖目标系统：系统上级目录保持 `755`（比如 `etc/ssh`），仅存放密钥的末级目录用 `700`（`var/lib/sops-nix`、`var/lib/tailscale`），私钥文件设为 `600`：

- `/var/lib/sops-nix/key.txt`：主机 age 私钥（直接调用 `nixos-anywhere` 时手动放入）
- `/var/lib/tailscale/tailscaled.state`：保留原 tailnet 身份（已有节点时）
- `/etc/ssh/ssh_host_*_key` 与 `.pub`：保留 SSH 主机密钥（可选）

### 两阶段安装

先进入 `nix develop`（`nixos-anywhere` 在 devshell 中），阶段一不碰磁盘，阶段二才抹盘。小内存或非 22 SSH 端口的 VPS 直接运行 `nixos-anywhere` 并加 `--build-on local` 避免安装环境 OOM（内网端口 22 且内存充足的机器如 k8s 节点才用 [just/anywhere.just](../../just/anywhere.just) 的 `just anywhere::kexec` 与 `just anywhere::install`）

1. 阶段一：拉取 kexec 镜像并切入安装环境（旧内核 ≥ 6.1 报 `PEFILE: Unsigned PE binary` 时加 `--kexec-extra-flags '-c'`，卡重连时 `Ctrl-C`）

   ```bash
   KEXEC=$(just anywhere::kexec-cache x86_64 nixos-26.05)
   nixos-anywhere -f .#<主机> --target-host root@<旧系统地址> --build-on local --ssh-port <旧系统端口> --kexec "$KEXEC" --phases kexec
   ```

2. 抹盘前核对（kexec 安装环境无 Tailscale，统一经 `<公网IP>` 端口 `22` 连接；全部确认后再执行阶段二）：
   - 执行 `ssh -p 22 root@<公网IP>`，确认目标盘符与网络/MTU 一致
   - 业务数据备份已验证可列出
   - `$EXTRA` 随装密钥齐备
   - VNC 控制台可登录，且知晓 sops 里的 root 口令

3. 阶段二：分区、安装并重启

   ```bash
   nixos-anywhere -f .#<主机> --target-host root@<公网IP> --build-on local --ssh-port 22 --phases disko,install,reboot --extra-files "$EXTRA"
   ```

### 装好之后

1. 在 Tailscale 控制台确认新节点 IP，更新 `~/.ssh/specific` 中 `<主机>` 别名指向该 Tailscale IP 与端口 `60223`（新系统已关闭公网 SSH），再以原 SSH 别名登录检查 `nixos-version`、网卡地址与 `tailscale status`
2. 立刻执行一次**不改任何配置**的 `just deploy <主机>`（否则首代缺少 deploy-rs 激活器，下次改动出错时自动回滚会失败）
3. 恢复业务数据并启动容器（见 [容器服务](06-containers.md)），确认无误后删除本机 `$EXTRA`

## 日常更新与回滚

```bash
just deploy-diff <主机>             # 查看待部署变更
just plan <主机> deploy             # 查看编译与下载量
just deploy <主机>                  # 远程部署，30 秒内确认失败自动回滚
just deploy <主机> --dry-activate   # 仅演练激活差异
```

- 改动防火墙、网络或 sshd 时不要绕过 `just deploy` 直接跑 `nixos-rebuild`；构建后勿再改已跟踪文件
- 已启用 `comin` 的 VPS（当前为 `vps-oc-arm`、`vps-cc`）会定时跟随 `main` 执行 `switch`；PAT 轮换见 [comin README](../../modules/features/homelab/comin/README.md)；若变更私有 `secrets` input 鉴权协议，旧系统需在目标机临时注入 `NIX_CONFIG="extra-access-tokens = github.com=$(cat /run/secrets/comin/github-pat)"` 手动引导一次
- kexec 后、抹盘前：在服务商 VNC 控制台强制重启即可回到旧系统
- 抹盘后连不上：通过 VNC 控制台重启在 GRUB 选上一代，或用 root 与 sops 口令登录排查；彻底回退旧系统需重装后恢复备份与 `tailscaled.state`
