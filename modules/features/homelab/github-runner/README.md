# Sakamoto 的 macOS Runner

只接收 [default.nix](default.nix) 指定的主分支工作流手动构建。先核对工作流和上游提交，再触发构建。作业钩子和 PF 都不能隔离不可信代码，禁止在这里运行外部 PR

## 首次部署与注册

1. 在数据卷所在 APFS 容器准备独立 CI 卷，配额必须按二进制 `150GiB` 创建（勿用十进制 `150g`，见 [volume.sh](volume.sh) 校验）。安装 Xcode，完成首次启动

   ```bash
   container=$(diskutil info -plist /Volumes/sakamoto-data | plutil -extract APFSContainerReference raw -)
   diskutil apfs addVolume "$container" APFS sakamoto-ci -quota 150GiB
   ```

2. 部署主机配置。launchd 创建服务目录，核对两卷后启用 CI 卷所有权，关闭该卷索引，在本机记录 UUID。未注册时服务正常退出
3. 在主机上用有仓库管理权限的账号运行下列命令。只向服务用户传一次性注册令牌，勿开启命令跟踪

   ```bash
   sudo -v
   gh api -X POST repos/shelken/tinycast/actions/runners/registration-token --jq .token |
     sudo -n -H -u _github-runner -- "$(command -v sakamoto-runner)" register &&
     sudo launchctl kickstart system/org.nixos.github-runner
   ```

首次接单前核对 PF 规则和网络隔离。监听期间会启用系统 PF，其他已加载的规则也会生效。启动器只写专用锚点，退出时清空该锚点并释放自己的引用。强制终止后由下次启动核对保留的令牌。外部重载 PF 后须重新检查规则

```bash
sudo launchctl print system/org.nixos.github-runner
log show --last 15m --predicate 'eventMessage CONTAINS "Runner"'
sudo pfctl -s info
sudo pfctl -a com.apple/sakamoto-ci -sr
```

## 读取作业报告

在 CI 卷的挂载点执行，按修改时间查看最近的报告。明细仅供本机排查，工作流日志只提示疑似重复下载

```bash
sudo -u _github-runner ls -lt runner/metrics | head
sudo -u _github-runner cat "runner/metrics/$report" | jq .
```

将 `report` 设为上一步列出的文件名。每次作业结束时清理超过 30 天的报告

- `volume_bytes.delta` 是整个 CI 卷的净变化，包含工作区、临时文件和构建产物。每次作业只读两次文件系统计数器
- `cache_before_gc_bytes` 是清理前各缓存的占用，只在周检或容量检查时附带。字段缺失表示没有目录读数。周检会遍历一次缓存目录，容量检查复用清理所需的扫描
- `network_bytes` 按工具汇总采样值（`git-remote-https` 因 macOS `nettop` 15 字符截断归入 `git-remote-http`）。查看 `similar_processes` 和 `similar_jobs` 找出单次或跨作业的重复流量，结合工具日志核实包名和版本。短进程可能漏记，`missed_samples` 只统计采样命令失败

## 更新与恢复

- **更新 Runner**：自动更新已关闭。同步更新 [default.nix](default.nix) 的版本和官方 ARM64 压缩包 SHA-256，空闲时部署，检查 GitHub 仓库的 Actions → Runners 状态
- **卷未就绪**：核对挂载点、配额与所有权。盘缺席时挂载后自动重试；检查失败只阻止此服务启动。修复后可用上面的 kickstart 命令重试
- **主动换盘**：先停止服务，确认新盘和配额，备份并移走 [volume.sh 的调用处](default.nix) 指定的 identity 文件，再重新部署。切勿在卷身份异常时直接解除校验
- **停用**：待作业结束后执行 `sudo launchctl bootout system/org.nixos.github-runner`，在 GitHub 仓库设置删除注册。核对 [network.sh](network.sh) 的专用锚点和令牌文件。如异常退出留下引用，核对 `sudo pfctl -s References` 后仅释放对应令牌，勿关闭全局 PF
- **卸载**：移除主机模块并部署。确认不再使用后，清理服务用户主目录中的注册凭据和私钥、本机卷标识、令牌文件及 CI 卷的 runner 子目录。撤回配置不会自动恢复卷权限和索引
