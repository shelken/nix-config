# github-runner

声明式托管 macOS GitHub Actions self-hosted Runner，所有选项、默认路径与日志位置见 [default.nix](default.nix)

## 设计决策

- **直接用 `pkgs.github-runner` 而不是 `nix-darwin` 内置服务**：内置 `services.github-runners` 强制要求 `nix.enable = true`，与 Determinate Nix 冲突；直接包装 `inputs.nixpkgs` 中带官方缓存的 `github-runner` 跟随 `flake.lock` 升级，避免手工维护压缩包哈希
- **以主用户 `LaunchAgent` 配合固定 `.app` 入口运行**：macOS 外置卷的 `RemovableVolumes` TCC 授权与 Xcode Keychain 均归属用户登录会话；官方 `actions/runner` 同样只支持 `LaunchAgent`。用固定 `.app`（[_launcher.swift](_launcher.swift) 常驻 `spawn + wait`，不随 `nixpkgs` 更新重编）承载身份，仅需在首次访问外置卷时点一次「允许访问可移动宗卷」，无需放宽 `/bin/sh` 权限或开启完全磁盘访问
- **用 `ACTIONS_RUNNER_HOOK_JOB_STARTED` 做作业准入、工作区自愈与缓存回收**：在任何 workflow 步骤与 `checkout` 执行前校验仓库属主、触发者与重跑者；对 PR 事件放行本人仓库分支，拒绝他人 PR 与外部 fork PR，避免在宿主执行外部来源作业。因持久自托管工作区与集群一次性 ARC Pod 不同，作业结束后 `$RUNNER_TEMP` 会清空而主仓库 `.git` 保留，Hook 在作业前自动清理残留 `.git/*.lock` 与失效 `git worktree` 记录，在不破坏增量拉取的前提下避免单个项目打补丁；同时每周最多顺手清理一次过期缓存与临时目录，复用同一 `.app` 授权
- **独立 APFS 卷统一承接工作区、默认产物与缓存**：外置数据盘承载 K3s Longhorn 与业务服务，单独建带 `-quota` 配额的 APFS 卷可硬隔离构建空间并单独关闭 Spotlight，避免写爆业务盘。宿主侧通过声明式 `com.apple.dt.Xcode` 偏好（`IDECustomDerivedDataLocation`）与 `TMPDIR`、包管理缓存环境变量兜底默认构建产物，避免逐个修改项目 workflow；LaunchAgent 仅保留 `Nice = 10` 让出 CPU，不开启 `LowPriorityIO`，避免宿主机常规磁盘活动触发 macOS `IOPOL_THROTTLE` 严重节流链接器
- **用 `pkgs.gost` 做私网拦截与流量记录**：通过 `HTTP_PROXY` / `HTTPS_PROXY` 将下载流量导向本机 `gost`，拦截 RFC1918 私网、Tailscale、回环与本地域名，刻意放行 `198.18.0.0/15`（FakeIP）与公网地址，确保外网请求继续走旁路由透明代理并统一记入流量日志

## 局限

- **同主用户文件系统边界**：Runner 运行在主用户 `LaunchAgent` 会话下，与主用户共享本机文件与钥匙串权限；准入 Hook 仅阻断他人触发与外部 fork PR，无法防御已放行工作流或上游代码内部的恶意逻辑。如需执行不可信代码，应改用独立机器或 VM
- **无外层 Seatbelt 沙箱**：macOS 不允许嵌套 `sandbox-exec`，为避免与 Xcode、SwiftPM 及 `diskutil` 打包流程冲突，未套用外层进程沙箱；网络拦截依赖环境变量走 `gost`，且 `gost` `bypass` 按请求目标字符串匹配，不拦截绕过环境变量的直连或公网域名 DNS Rebinding
- **依赖登录会话与首次 TCC 授权**：与同机 `OrbStack`、`lima-host` 相同，宿主机重启后需主用户处于登录态才会拉起服务；首次接入外置卷须在桌面确认一次「可移动宗卷」授权，若手动删除该 `.app` 或变更启动器源码重编，需重新授权一次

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
  github-runner-traffic
  github-runner-traffic -a
  ```

- **查看服务状态与日志**（日志路径见 [default.nix](default.nix) 中的 `StandardOutPath`）

  ```bash
  launchctl print gui/$(id -u)/space.ooooo.github-runner-<instance>
  launchctl print gui/$(id -u)/space.ooooo.github-runner-proxy
  tail -n 100 "$RUNNER_LOG"
  ```
