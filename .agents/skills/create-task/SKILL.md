---
name: create-task
description: 当需要在特定机器（如 mio）或全部机器上创建、修改、测试声明式定时任务（Task）时阅读该技能
---

# 声明式定时任务 SOP

用于指导 Agent 在 macOS 节点上创建、修改与验证轻量级声明式定时任务

## 任务规范

- 在所属功能模块声明 `shelken.tasks.<name>`。主机通过功能选项选择策略，参考 `modules/features/virt/docker.nix`
- 仅一台主机使用的功能也放在 `modules/features/`。由主机的 `default.nix` 导入同名系统模块，参考 `modules/features/dev/github-profile.nix` 与 `hosts/mio/default.nix`
- Home Manager 模块声明用户任务，Darwin 模块声明 root 任务，参考 `modules/features/nix/nix-gc.nix`

## 字段定义与规则

| 字段     | 类型      | 默认值 | 约束与说明                                                                             |
| -------- | --------- | ------ | -------------------------------------------------------------------------------------- |
| `script` | bash 脚本 | 必填   | 脚本正文，构建期经 `bash -n` 语法检查（shellcheck 只覆盖框架生成的包装脚本，不含正文） |

其余字段的类型、默认值与约束见 `lib/tasks.nix` 里各选项的 `description`

## 创建流程

### 1. 编写任务文件

在所属模块中声明：

```nix
shelken.tasks.example = {
  when = "3:15";
  script = ''echo "task triggered"'';
};
```

### 2. 验证声明

用 `git add` 跟踪新增文件。用 `nix eval` 检查目标主机对应层的 `shelken.tasks.<name>` 调度字段。构建或应用前先取得用户授权

### 3. 查看调度表

`ntask ls` 读的是已部署的 launchd 任务（用户态 `~/Library/LaunchAgents`、root 态 `/Library/LaunchDaemons`）。应用后（用户态任务 `just hm`、root 任务 `just sw`，均需用户授权）检查任务是否正确列出:

```bash
ntask ls
```

状态表每行显示 LOADED（launchd 里是否已装载）、LAST RUN（上次运行时间）与 RESULT（上次结果）

### 4. 手动运行与验证

调用统一管理 CLI 验证执行与排障:

```bash
# 手动运行任务（默认环境与 launchd 一致；root 任务自动引导 sudo）
ntask run <name>

# 完整模拟 launchd 唤起（额外启用 jitter、通知与 launchd 日志标记）
ntask run --as-launchd <name>

# 查看任务详情：调度、日志与 plist 路径、launchd 状态
ntask info <name>

# 查看日志：默认只显示最近一次运行，-f 跟随实时输出
ntask log <name>
ntask log <name> -f
```

## 常见排坑指南

- 任务在 `ntask ls` 中未列出：检查主机是否导入所属功能、任务是否启用、模块变更是否已应用。新增模块或文件还要检查是否已执行 `git add`
- 调用 omp/pi 的任务报 `API key ending in _KEY`：任务不经 sec-run，环境里没有 provider 要的变量，变量名被当成字面量发出。在 `secrets` 里声明对应的 `op://` 引用
- 脚本内命令报 `command not found`：在任务文件的 `packages` 列表中声明该工具包，避免硬编码 store 绝对路径；若任务调用外部项目且项目已有 `mise.toml`，优先只声明 `mise`（加必要基础工具如 `git`），脚本内 `cd` 进项目目录后经 `mise exec --` 执行
- 时间格式解析报错：`when` 必须为 `"H:M"` 格式，不支持标准 cron 表达式
- root 任务清理日志失败：检查日志目录权限，确认任务声明在 Darwin 模块，并在手动测试时使用 `sudo task-<name>`
