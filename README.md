<h3 align="center">
  <img src="https://images.weserv.nl?url=https://avatars.githubusercontent.com/u/33972006?v=4&fit=cover&mask=circle&maxage=7d" width="100" alt="Logo"/><br/>
  <img src="https://raw.githubusercontent.com/catppuccin/catppuccin/main/assets/misc/transparent.png" height="30" width="0px"/>
  <img src="https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons/svg/nixos.svg" height="15" /> NixOS Config for <a href="https://github.com/shelken">Shelken</a>
  <img src="https://raw.githubusercontent.com/catppuccin/catppuccin/main/assets/misc/transparent.png" height="30" width="0px"/>
</h3>

<h6 align="center">
  <a href="#结构">结构</a>
  ·
  <a href="#darwin">Darwin</a>
  ·
  <a href="#部署">部署</a>
  ·
  <a href="docs/user-guide/README.md">用户指南</a>
  ·
  <a href="#引用">引用</a>
</h6>

<p align="center">
  <img src="https://raw.githubusercontent.com/catppuccin/catppuccin/main/assets/palette/macchiato.png" width="400" />
</p>

<p align="center">
  <a href="https://nixos.org/"><img src="https://img.shields.io/badge/NixOS-26.11-informational.svg?label=&style=for-the-badge&logo=nixos&color=EED49F&logoColor=D9E0EE&labelColor=363A4F"></a>
  <a href="https://github.com/shelken/nix-config"><img src="https://img.shields.io/github/repo-size/shelken/nix-config?style=for-the-badge&logo=github&labelColor=363A4F&color=8AADF4"></a>
  <a href="https://github.com/shelken/nix-config/commits"><img src="https://img.shields.io/github/last-commit/shelken/nix-config?logo=nixos&labelColor=363a4f&color=f5a97f&style=for-the-badge"></a>
</p>

&nbsp;

# 结构

按功能组织配置，同一软件的 nix-darwin、NixOS 与 Home Manager 声明写在同一处；主机只选一个主角色与按需附加角色，功能自行声明归属

加软件、启用可选功能与新增主机的步骤见 [功能与角色](docs/user-guide/02-features.md)，设计原因见 [ADR 0004](docs/adr/0004-dendritic-feature-modules.md)

# darwin

![](https://cdn.jsdelivr.net/gh/shelken/picbed@main/uPic/2025-08/VRa3Gk_eXkZdS.png)

## 初始化

前提：新机 macOS 账户名须与 `vars/default.nix` 的 `username`（`shelken`）一致，且 1Password 的 `Secrets` vault 已备好：

- `op://Secrets/nix-secrets-ro/credential`：仅对私有仓库 `secrets.nix` 有只读权限的 GitHub Fine-grained PAT（所有机器共用，仅供首次引导使用，避免每台新机都在 sops 里另配 token）
- `op://Secrets/age-<主机>/credential`：启用 `shelken.secrets.enable = true` 的主机专属 age 私钥（`API Credential`）
- `op://Secrets/ssh-ooooo`：工作站主 SSH 密钥（引导工作站时导出至 `~/.ssh/id_ed25519` 并强制设强口令，由原生 `ssh-agent` 管理）

### 0. 在已有开发机（如 `mio`）登记新主机

1. 新增 `hosts/<主机>/default.nix` 与 `hosts/<主机>/home.nix`，在 `hosts/default.nix` 登记 `type`、`system`、`darwin-modules`、`home-modules`
2. 需要解密 sops 密文时：
   - 在 `default.nix` 设 `shelken.secrets.enable = true`，在 `home.nix` 设 `sops.defaultSopsFile = mylib.mkSopsFile "hosts/<主机>.yaml"`
   - `age-keygen -pq` 生成设备钥，私钥备份至 `secrets.nix/sops/secrets/age.yaml` 并存入 1Password（`op://Secrets/age-<主机>/credential`），公钥加入 `.sops.yaml`
   - 在 `.sops.yaml` 为 `sops/secrets/hosts/<主机>\.yaml$` 新增 `creation_rules` 并新建对应主机密文（仅需个人 GitHub 登录态、`ai` 或 `nix-access-tokens` 的 Darwin 主机才在该文件写入 `github/cli-token`，当前仅 `mio` 与 `yuuko`；涉及其他共享密文时执行 `sops updatekeys`），提交并推送 `secrets.nix`
   - 回到 `nix-config` 执行 `just upp secrets`，提交并推送

### 1. 在新机完成首次部署

```bash
# 1. 安装 Homebrew 与 Determinate Nix
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
eval "$(/opt/homebrew/bin/brew shellenv)"
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix \
  | sh -s -- install --determinate
source /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh

# 2. 克隆仓库并运行单入口引导脚本（以 1Password 为唯一认证入口）
git clone https://github.com/shelken/nix-config.git ~/nix-config && cd ~/nix-config
./utils/script/bootstrap-darwin.sh mio

# 3. 打开新 shell 后日常应用（仅 workstation 需本机切换，当前仅 mio；其他 Darwin 主机日常由 mio 经 just deploy 远程部署）
just sw
```

## 日常命令

构建、切换、更新 inputs 的命令见 [快速上手](docs/user-guide/00-quickstart.md)

## 卸载

```bash
sudo darwin-uninstaller
/nix/nix-installer uninstall
```

## 常见问题

- **切换 Homebrew 为官方源**：`git -C "$(brew --repo)" remote set-url origin https://github.com/Homebrew/brew`
- **私有 `secrets` 拉取失败**：已启用 `nix-access-tokens` 的主机（当前仅 `mio`、`yuuko`）检查 `~/.config/nix/access-tokens.conf` 是否由 sops 模板生成、其中 `github/cli-token` 是否过期；未启用该模块的 Darwin 主机（`sakamoto`、`ling`）改由 `mio` 远程 `just deploy` 或显式传 `NIX_CONFIG`；nix 以 `github:` fetcher 拉取，鉴权走 `extra-access-tokens`，不走 git credential
- **Font 文件提示等待 lock 锁**：`sudo rm -rf /nix/store/**.lock`
- **Homebrew Cask 已安装仍重复安装**：因包更名（如 `squirrel` 改为 `squirrel-app`）导致 `Caskroom` 残留旧目录，清理 `$(brew --prefix)/Caskroom/<旧名>` 后重试
- **手动删除 `/nix/store` 条目后提示 `No such file or directory`**：做一次小改动切换新代并 GC 旧代，执行 `nix store delete <缺失路径>`，再撤销改动重新 switch
- **提示 `Operation not permitted`**：在系统设置给 nix 完整磁盘访问权限
  ![](assets/imgs/README_2024-09-19_01-08-46.png)
- **安装 Homebrew 或拉取 Go 模块失败（即使设置了代理）**：尝试使用手机热点配合 Quantumult X 代理
  ![](assets/imgs/README_2024-11-16_21-25-22.png)

# 部署

```bash
just deploy-diff                                              # 检查各主机待部署差异
just deploy-all                                               # macOS 逐台、普通 NixOS 并发、k3s 滚动部署
just deploy <主机>                                            # 远程部署单台主机
just gen-image [x86_64|aarch64] [--builder ...] [--compress]  # 生成通用 UEFI VM 镜像，保存到 ~/Downloads/
just gen-image hk1box-usb --builder hk1box                    # 在 HK1 Box 构建救援镜像，保存到 ~/Downloads/hk1box-usb.img.zst
```

完整配方见 `just --list`，远程装机与回滚见 [VPS 指南](docs/user-guide/05-vps.md)

# 引用

> 配置参考来源

- [ryan4yin's nix-config](https://github.com/ryan4yin/nix-config) `*`主要配置来源
- [khaneliman/khanelinix](https://github.com/khaneliman/khanelinix) `*`早期参考的 Snowfall 结构
- [mightyiam/dendritic](https://github.com/mightyiam/dendritic) `*`当前按功能组织的 Dendritic 模式
- [flake-parts modules](https://flake.parts/options/flake-parts-modules.html) 与 [import-tree](https://github.com/denful/import-tree)：Dendritic 的实现基础
- [catppuccin/catppuccin](https://github.com/catppuccin/catppuccin) `*`主题配色
- [Web结构化展示nix-darwin,home-manager,nixos等所有的选项](https://mynixos.com/flakes)
- [Home Manager Options](https://home-manager-options.extranix.com)
- [Nix Darwin Configuration Options](https://daiderd.com/nix-darwin/manual/index.html)
- [NixOS Packages Search](https://search.nixos.org/packages)
- [NixOS Options Search](https://search.nixos.org/options)
- [NUR - 社区包搜索](https://nur.nix-community.org)
- [NixOS 与 Flakes 一份非官方的新手指南](https://nixos-and-flakes.thiscute.world/zh) `*`中文教程

# 许可证

[MIT](LICENSE)
