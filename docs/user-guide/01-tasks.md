# 声明式定时任务

所有字段定义与默认值见 [lib/tasks.nix](../../lib/tasks.nix)，设计约束与 `mise.toml` 项目写法见 [tasks README](../../modules/features/system/tasks/README.md)

## 启用功能自带的任务

例如，在主机的 `default.nix` 启用 OrbStack 镜像回收：

```nix
shelken.docker.imageGc.enable = true;
```

默认关闭。启用后，每周日 04:30 删除创建超过 14 天且没有容器引用的镜像。设为 `false` 可停止后续清理

## 添加任务

只有一台主机需要时，在[主机配置](../../hosts/mio/default.nix)中导入[对应功能](../../modules/features/dev/github-profile.nix)。用户任务和 root 任务不能同时启用同一个名称。

下面的 `health-check` 是用户任务，写在功能的 Home Manager 模块中：

```nix
shelken.tasks.health-check = {
  when = "3:15";
  packages = [ pkgs.curl ];
  script = "curl --fail --silent https://example.com/health >/dev/null";
};
```

1. 在 Home Manager 模块参数中引入 `pkgs`。需要 root 权限时，将任务声明写在 Darwin 模块中
2. 用 `git add` 跟踪新增文件。用户任务运行 `just hm`，root 任务运行 `just sw`
3. 运行 `ntask ls` 查看结果。临时停用时将任务的 `enable` 设为 `false` 并重新应用

## 命令

```bash
ntask ls            # 查看所有已部署任务状态
ntask log <名>      # 查看最近一次日志（支持 -n N、-f、--all）
ntask run <名>      # 按 launchd 隔离环境前台执行并写日志
ntask info <名>     # 查看调度、日志与 plist 路径
```

完整子命令与参数运行 `ntask help -v` 查看
