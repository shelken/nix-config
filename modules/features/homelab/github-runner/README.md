# github-runner

声明式托管 macOS GitHub Actions self-hosted Runner，所有选项、默认路径与日志位置见 [default.nix](default.nix)

## 设计决策

- **直接用 `pkgs.github-runner` 而不是 `nix-darwin` 内置服务**：内置 `services.github-runners` 强制要求 `nix.enable = true`，与 Determinate Nix 冲突；直接包装 `pkgs.github-runner` 跟随 `flake.lock` 升级，避免手工维护压缩包哈希
- **按仓库多实例声明**：GitHub 个人账号不支持跨仓库共享单个 Runner，每个接入仓库对应一个实例，所有实例共用同一份外置卷缓存与本机代理
- **独立 APFS 卷存放工作区与缓存**：外置数据盘承载 K3s Longhorn 与业务服务，单独建带 `-quota` 配额的 APFS 卷可以硬隔离构建空间并单独关闭 Spotlight，避免写爆业务盘
- **用 `sandbox-exec` + `pkgs.gost` 做网络隔离与流量记录**：Runner 进程树默认套 Seatbelt 规则，内核级拒绝所有直连 IP 出站，仅放行本机 `gost` 代理端口；`gost` 运行在沙箱外，拦截 RFC1918 私网、Tailscale、本机回环与内网域名，同时刻意放行 `198.18.0.0/15`（FakeIP）与公网地址，确保外网请求继续走旁路由（如 `hk1box`）透明代理并统一记入流量日志
- **隔离边界**：本方案不启用宿主全局 PF，零宿主机网络副作用；但 `gost` 的 `bypass` 按请求目标字符串匹配，不拦截公网域名经 DNS Rebinding 解析到内网 IP 的情形，且 Runner 仍运行在宿主系统上。请勿将公开仓库的不可信 `pull_request` 工作流直接指向宿主 Runner，强隔离场景应改用 VM

## 密钥约定（`secrets.nix`）

在 GitHub 生成 Fine-grained PAT，勾选目标仓库并授予 `Administration: Read and write` 权限，写入主机密文 `sops/secrets/hosts/<host>.yaml`：

```yaml
github-runner:
  token: <github_pat_...>
```

令牌仅在实例首次未注册时使用；已注册实例依赖本地 `.runner` 凭据维持连接，PAT 过期不会导致现有实例掉线。Darwin 的用户态 `sops-nix` 密钥由登录会话或 Home Manager 激活渲染，首次注册或删除 `.runner` 重注册前须确保宿主已激活该密文

## 首次建卷与扩展新项目

- **准备外置 CI 卷**（在与数据卷同属的 APFS 容器创建带配额的独立卷并关闭索引，变量名按实际卷名替换）

  ```bash
  DATA_VOL="<data-volume>"
  CI_NAME="<ci-volume-name>"
  container=$(diskutil info -plist "$DATA_VOL" | plutil -extract APFSContainerReference raw -)
  diskutil apfs addVolume "$container" APFS "$CI_NAME" -quota 150GiB
  sudo mdutil -i off "/Volumes/$CI_NAME"
  ```

- **接入新的 Mac/iOS 项目**
  1. 在 GitHub 更新该 PAT 的仓库列表，勾选新仓库（不改密文）
  2. 在主机配置（如 [hosts/sakamoto/default.nix](../../../../hosts/sakamoto/default.nix)）的 `shelken.githubRunner.instances` 增加一项并部署

## 观测与排障

- **统计未命中缓存的高频大流量来源域名**（附带 `-a` 包含已轮转的 `.gz` 历史日志，`-n` 调整条数）

  ```bash
  sudo github-runner-traffic
  sudo github-runner-traffic -a
  ```

- **查看服务状态与日志**（日志路径见 [default.nix](default.nix) 中的 `StandardOutPath`）
  ```bash
  sudo launchctl print system/org.nixos.github-runner-<instance>
  sudo launchctl print system/org.nixos.github-runner-proxy
  tail -n 100 "$RUNNER_LOG"
  ntask info github-runner-cache-gc
  ```
