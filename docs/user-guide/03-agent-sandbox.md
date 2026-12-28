# Agent 沙箱日常使用

机制、术语与配置字段见 [沙箱 README](../../modules/features/ai/sandbox/README.md)，完整子命令运行 `sb --help` 查看

## 首次启用

1. 应用配置并新开终端：
   ```bash
   just hm
   ```
2. 确保宿主共享目录 `~/Code/kaiyuan` 存在：
   ```bash
   mkdir -p ~/Code/kaiyuan
   ```
3. 进入位于挂载根（默认 `~/Code`、`~/nix-config`）内的项目目录，启动 Agent：
   ```bash
   cd ~/Code/my-app
   omp-sb            # 启动 OMP，参数原样透传；启动 pi 用 pi-sb
   ```

首次启动会自动建卷、拉起主 VM 并执行一次 `sb sync`，耗时数分钟；如需快速验证可用性，可运行 `omp-sb --model=<provider/model> -p '只回复 OK'`

## 日常操作

### 多开、共享目录与临时命令

- **多开**：在不同终端分别运行 `omp-sb` 或 `pi-sb` 即可；同项目并发时避免同时改同一文件
- **共享目录**：所有上下文默认可读写 `~/Code/kaiyuan`，无需项目配置或 `sb trust`，修改直接写回宿主
- **临时命令**：`sb run git status` 跑单条命令，`sb shell`（或 `sb run -t bash`）进入当前项目上下文

### Git worktree

主工作区和所有现存关联 worktree 的真实路径都必须在 `mount_roots` 内，任一越界会导致启动上下文失败。满足条件时，从 Git 项目启动上下文，`sb` 会自动挂载主工作区和所有现存关联 worktree，并在宿主创建、挂载 `~/Code/worktrees/<主仓库名>`。同名仓库共用该目录

1. 在宿主进入 Git 项目并启动上下文（假设主仓库在 `~/Code/my-app`）：
   ```bash
   cd ~/Code/my-app
   omp-sb            # 或用 sb shell 进入交互 shell
   ```
2. 在沙箱内从项目根创建新的 worktree 并进入：
   ```bash
   git worktree add -b fix-login ../worktrees/my-app/fix-login
   cd ../worktrees/my-app/fix-login
   ```

沙箱内 `~` 展开为 `/root`，不能写 `~/Code/...`。也可以使用完整宿主绝对路径：

```bash
git worktree add -b fix-login /Users/<你>/Code/worktrees/my-app/fix-login
cd /Users/<你>/Code/worktrees/my-app/fix-login
```

宿主和当前上下文立即可见新 worktree，后续同仓库上下文会自动发现它

### 误删项目文件恢复

每次启动前宿主都会尝试建 APFS 本地快照（失败只告警不阻断启动），发现误删需尽快恢复（磁盘紧张时系统会自动回收）：

```bash
tmutil listlocalsnapshots /
```

可在 Finder 打开项目目录后通过 Time Machine 恢复，或用命令行只读挂载快照拷回：

```bash
mkdir /tmp/snap
sudo mount_apfs -o rdonly -s com.apple.TimeMachine.<时间>.local /System/Volumes/Data /tmp/snap
cp -R /tmp/snap/Users/<你>/Code/<项目>/<文件> ~/Code/<项目>/
sudo umount /tmp/snap
```

## 项目授权（`.sandbox.yaml`）

项目需要宿主凭据、私网服务，或访问 `shared_paths` 和 worktree 之外的目录时，在项目根创建 `.sandbox.yaml`：

```yaml
imports:
  - src: ~/.kube/home-ops.yaml
    target: ~/.kube/home-ops.yaml
network:
  - "192.168.1.10" # 或 IP:端口
paths:
  - ~/Code/shared-lib
  - ~/Code/design-docs:ro
```

写完或修改后先检查授权清单，再批准，否则启动直接报错：

```bash
sb plan
sb trust
```

## 补充工具

- **单项目工具**：写入项目 `mise.toml`，在沙箱内执行：
  ```bash
  sb run bash -c 'mise trust && mise install'
  ```
- **全局工具**：在对应功能模块或 [tools-base.nix](../../modules/features/dev/tools-base.nix) 中登记 `shelken.dev.tools`：
  ```nix
  shelken.dev.tools = {
    yq.package = "yq-go";
    bun.mise = "1.4.2";
  };
  ```
  随后应用配置并同步到沙箱（宿主侧 mise 工具另需 `mise install`）：
  ```bash
  just hm
  sb sync
  ```

## 改配置与运维

改 OMP、pi 配置或能力上限 [sb.yaml](../../modules/features/ai/sandbox/sb.yaml) 后，在宿主执行：

```bash
just hm
sb sync            # 改了插件或 mise 工具清单时补齐
```

修改 `sb.yaml` 中的 `shared_paths`、`worktree_root` 或 `network.default_grant` 后，新开上下文生效，不会触发主 VM 重建；只改 `volume.size` 也不改变 VM 指纹（不会扩容已有卷，仅新建卷时读取）；其余会改变 VM 指纹的配置需等上下文空闲后重建主 VM

```bash
sb status          # 查看主 VM 状态、上限是否一致与缺失工具
sb plan            # 查看当前项目实际授权与批准状态
sb down            # 停止主 VM（空闲超时也会自动停止）
sb rm              # 删除主 VM（保留数据卷；--force 强删）
```

## 远程委派、节点状态与清理

通过 `sb delegate` 可把任务派发到远端节点（默认 `yuuko`，传 `--node local` 在本机执行）在沙箱中后台运行，支持 PR 交付（默认）与只读报告两种模式：

```bash
sb delegate run "修复登录页空指针"                          # 派发并在完成后自动推送分支、开 PR
sb delegate run --mode report --wait "梳理鉴权模块调用链"    # 只读报告模式并阻塞等待结果
sb delegate ls                                             # 查看默认节点任务列表
sb delegate log <任务ID>                                   # 查看任务元信息、输出与日志
sb delegate wait <任务ID> --json                           # 等待任务进入终态并输出 JSON
```

查看本机与远端节点的 VM、任务和磁盘占用，或清理过期任务与未引用仓库缓存：

```bash
sb nodes                                                   # 汇总本机与配置节点状态
sb gc --node yuuko --dry-run                               # 预览清理 7 天前的终态任务
sb gc --node yuuko --days 7 --all-repos                    # 清理过期任务及无引用 bare 仓库缓存
```
