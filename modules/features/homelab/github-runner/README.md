# github-runner

声明式托管 macOS GitHub Actions self-hosted Runner，所有选项、默认路径与日志位置见 [default.nix](default.nix)

## 设计决策

- **直接用 `pkgs.github-runner` 而不是 `nix-darwin` 内置服务**：内置 `services.github-runners` 强制要求 `nix.enable = true`，与 Determinate Nix 冲突；直接包装 `pkgs.github-runner` 跟随 `flake.lock` 升级，避免手工维护压缩包哈希
- **按仓库多实例声明**：GitHub 个人账号不支持跨仓库共享单个 Runner，每个接入仓库对应一个实例，所有实例共用同一份外置卷缓存与流量日志代理
- **独立 APFS 卷存放工作区与缓存**：外置数据盘承载 K3s Longhorn 与业务服务，单独建带 `-quota` 配额的 APFS 卷可以硬隔离构建空间并单独关闭 Spotlight，避免写爆业务盘
- **用 `pkgs.gost` 显式 HTTP 代理记录重复下载**：通过 `HTTP_PROXY` / `HTTPS_PROXY` 指向本机 `gost` 代理，不解密 TLS、不写常驻轮询脚本，按连接将目标 `host` 与字节数落盘为 JSONL，方便定位未命中缓存的重复大流量来源；不需要观测时可将 `trafficLog.enable` 设为 `false`
- **不做宿主 PF 网络隔离**：macOS `launchd` 无网络命名空间，且宿主 PF 难以防御不可信代码又易误伤本机代理与 DNS；仅依靠隐藏账号 `_github-runner` 隔离普通文件权限，需要强隔离场景应改用 VM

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

- **统计未命中缓存的高频大流量来源域名**（`TRAFFIC_LOG` 取 [default.nix](default.nix) 中的 `trafficLogPath`；HTTPS CONNECT 的 `host` 与字节数分属同 `sid` 的两条记录，明文 HTTP 需排除无 `host` 的汇总行；如需包含已轮转的 `.gz` 历史日志，将输入改为 `gzcat -f "$TRAFFIC_LOG"*`）

  ```bash
  sudo jq -s '
    [
      group_by(.sid)[]
      | (map(select(.host != null and (.outputBytes != null or .inputBytes != null)))) as $direct
      | if ($direct | length) > 0 then
          $direct[] | {host, bytes: (.outputBytes // 0)}
        else
          (map(.host) | map(select(. != null)) | first) as $h
          | select($h != null)
          | {host: $h, bytes: (map(.outputBytes // 0) | add)}
        end
    ]
    | group_by(.host)
    | map({host: .[0].host, count: length, mb: ((map(.bytes) | add) / 1048576 | round)})
    | sort_by(-.mb)
    | .[:15]
  ' "$TRAFFIC_LOG"
  ```

- **查看服务状态与日志**（日志路径见 [default.nix](default.nix) 中的 `StandardOutPath`）

  ```bash
  sudo launchctl print system/org.nixos.github-runner-<instance>
  sudo launchctl print system/org.nixos.github-runner-proxy
  tail -n 100 "$RUNNER_LOG"
  ntask info github-runner-cache-gc
  ```
