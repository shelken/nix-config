# OMP 与 pi 调用模型

用户在沙箱里运行 OMP 或 pi，它们能写自己的数据库、发现家里模型服务上的模型，并完成一次对话

## Sub-features

- `omp-db` OMP 数据库建在 `/data/xdg/data/omp`（`agent.db`、`models.db`），不写 `~/.omp/agent`
- `omp-discovery` `models.yml` 里声明了 `discovery` 的 provider（`cpa`、`mp`）都走网关域名，经 `sb.yaml` 的 `default_grant` 访问，同时出现在模型列表；模型数量随上游变化
- `omp-chat` 用 `$MODEL` 固定测试模型完成一次单轮对话
- `omp-no-project-grant` 项目不写 `.sandbox.yaml` 也能访问模型服务
- `pi-packages` pi 首次启动安装沙箱清单中的 packages；清单排除 `simple-plannotator`、`pi-sounds`、`pi-fff`，无需编译 `node-pty`；沙箱 settings 不含 `sandboxExclude` 键；之后启动复用已安装的包
- `pi-chat` 发现缓存为空时，`pi -p --model <动态模型>` 第一次就能解析并完成一次单轮对话

## How to get to it (user POV)

- `omp-sb --model=<模型> -p '<提示>'`
- `omp-sb` 交互会话
- `sb run omp …`
- `pi-sb --model=<模型> -p '<提示>'`（等价于 `sb run pi …`）
- `sb run pi …`

## Driving it with verify.sh

Preconditions:

- 首次启动已完成，测试项目没有 `.sandbox.yaml`

- **列出 provider。** 运行 `$V run providers -- $V sb run bash -c 'omp models | grep -E "^[a-z].*\([0-9]+\)$"'`。输出同时含 `cpa (` 与 `mp (`，括号里的模型数量随上游变化，不要写死
- **单轮对话。** 运行 `$V run chat -- timeout 120 $V sb run omp --model="$MODEL" -p '只回复两个字母：OK'`。`chat.out` 含 `OK`，`chat.rc` 为 `0`
- **数据库位置。** 运行 `$V msb exec sb-main -- bash -c 'ls /data/xdg/data/omp/agent.db /data/xdg/data/omp/models.db; test ! -e /root/.omp/agent/agent.db && test ! -e /root/.omp/agent/models.db'`。两个 DB 都存在，`/root/.omp/agent` 下没有这两个文件
- **pi 沙箱清单。** 运行 `$V run pi-settings -- $V sb run cat /root/.pi/agent/settings.json`。`pi-settings.rc` 为 `0`，输出不含 `simple-plannotator`、`pi-sounds`、`pi-fff`，也不含 `sandboxExclude` 键
- **pi 首启装包与冷缓存对话。** 清空运行状态：`$V msb exec sb-main -- rm -rf /data/home/.pi/agent/npm /data/home/.pi/agent/git /data/home/.pi/agent/cache`。运行 `$V run pi-first -- timeout 300 $V sb run pi --model "$MODEL" -p '只回复 OK'`。`pi-first.out` 含 `OK`，`rc` 为 `0`（首次启动会安装 packages，可能耗时，保留已安装的包供后续启动复用）。运行 `$V msb exec sb-main -- find /data/home/.pi/agent -type d -name node-pty`，输出为空
- **pi 对话。** 运行 `$V run pi-chat -- timeout 150 $V sb run pi --model "$MODEL" -p '只回复 OK'`。`pi-chat.out` 含 `OK`，`rc` 为 `0`，stderr 没有装包进度
- **并发首启。** 新数据卷上同时启动多个 pi，只有一部分成功，其余报 `Model "…" not found`；装完之后同时启动多个全部成功，没有查根因。验证并发时先单独首启一次，再并发

## Gotchas

- `--model="$MODEL"` 用于固定测试模型与思考档，不代表默认模型计费更高；模型不可达时 OMP 反复重试看起来像卡住，用 `timeout`
- 模型列表只剩 `anthropic`（没有 `cpa`、`mp`）时，查 `/data/xdg/state/omp/logs/omp.*.log` 里的 `model discovery failed`
- `SQLITE_CANTOPEN … /root/.omp/agent/agent.db` 表示 `/data/xdg/data/omp` 不存在
- 调 pi 不要用 `anthropic/` 模型
