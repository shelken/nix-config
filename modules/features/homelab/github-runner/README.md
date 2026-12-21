# github-runner

声明式托管 macOS GitHub Actions self-hosted Runner，所有选项与默认值见 [default.nix](default.nix)

## 设计决策

- **直接用 `pkgs.github-runner` 而不是 `nix-darwin` 内置服务**：内置 `services.github-runners` 强制要求 `nix.enable = true`，与 Determinate Nix 冲突；直接包装 `pkgs.github-runner` 跟随 `flake.lock` 升级，避免手工维护压缩包哈希
- **按仓库多实例声明**：GitHub 个人账号不支持跨仓库共享单个 Runner，每个接入仓库对应一个实例，所有实例共用同一份外置卷缓存与流量日志代理
- **独立 APFS 卷存放工作区与缓存**：外置数据盘承载 K3s Longhorn 与业务服务，单独建带 `-quota` 配额的 APFS 卷可以硬隔离构建空间并单独关闭 Spotlight，避免写爆业务盘
- **用 `pkgs.gost` 透明代理记录重复下载**：不解密 TLS、不写常驻轮询脚本，通过本机 HTTP 代理直接将每条连接的目标 `host` 与字节数落盘为 JSONL，方便定位未命中缓存的重复大流量来源；不需要观测时可将 `trafficLog.enable` 设为 `false`
- **不做宿主 PF 网络隔离**：macOS `launchd` 无网络命名空间，且宿主 PF 难以防御不可信代码又易误伤本机代理与 DNS；仅依靠隐藏账号 `_github-runner` 隔离普通文件权限，需要强隔离场景应改用 VM

## 密钥约定（`secrets.nix`）

在 GitHub 生成 Fine-grained PAT，勾选目标仓库并授予 `Administration: Read and write` 权限，写入主机密文 `sops/secrets/hosts/<host>.yaml`：

```yaml
github-runner:
  token: <github_pat_...>
```

令牌仅在实例首次未注册时使用；已注册实例依赖本地 `.runner` 凭据维持连接，PAT 过期不会导致现有实例掉线

## 首次建卷与扩展新项目

- **准备外置 CI 卷**（在同一 APFS 容器中创建带配额的独立卷并关闭索引）

  ```bash
  container=$(diskutil info -plist /Volumes/sakamoto-data | plutil -extract APFSContainerReference raw -)
  diskutil apfs addVolume "$container" APFS sakamoto-ci -quota 150GiB
  sudo mdutil -i off /Volumes/sakamoto-ci
  ```

- **接入新的 Mac/iOS 项目**
  1. 在 GitHub 更新该 PAT 的仓库列表，勾选新仓库（不改密文）
  2. 在主机配置（如 [hosts/sakamoto/default.nix](../../../../hosts/sakamoto/default.nix)）的 `shelken.githubRunner.instances` 增加一项并部署

## 观测与排障

- **统计未命中缓存的高频大流量来源域名**

  ```bash
  sudo jq -s '
    group_by(.host)
    | map({host: .[0].host, count: length, mb: ((map(.outputBytes // 0) | add) / 1048576 | round)})
    | sort_by(-.mb)
    | .[:15]
  ' /private/var/lib/github-runner/traffic.jsonl
  ```

- **查看服务状态与日志**

  ```bash
  sudo launchctl print system/org.nixos.github-runner-tinycast
  sudo launchctl print system/org.nixos.github-runner-proxy
  tail -n 100 /Library/Logs/github-runner-tinycast.log
  ntask info github-runner-cache-gc
  ```
