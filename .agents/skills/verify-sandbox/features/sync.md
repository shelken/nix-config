# 工具补齐

`sb sync` 把登记的 mise 工具和 OMP 插件补齐到沙箱，多个 sync 同时执行时排队（上限 600 秒，超时非零退出）。mise 工具只补缺；OMP 插件按清单对齐：已一致时跳过，缺失时恢复，清单外的插件和旧登记表被删除，保留下载缓存。项目自己的 mise 工具由上下文内的 `mise install` 安装，同样写入共用层。当前沙箱 OMP 插件清单为 `@dietrichgebert/ponytail`、`@shelken/copy-cut`、`@shelken/pi-auto-model-prompts`、`@shelken/pi-guard`，没有私有 git 插件依赖（`omp-antigravity-bridge` 在 `sandboxExclude` 被排除）。

## Sub-features

- `sync-noop` 工具已齐时 mise 不再下载，OMP 插件与清单一致时跳过安装
- `sync-serial` 两个 sync 同时启动时串行完成，都成功
- `sync-tty` 在真实终端里 `sb sync` 能执行（msb 的 `--stream` 在 stdin 是终端时报错，文案为 `--stream requires piped stdin or --no-stdin`）；stdin 是终端、stdout 被管道时 `sb run` 也能执行
- `sync-plugins` OMP 插件清单为 `@dietrichgebert/ponytail`、`@shelken/copy-cut`、`@shelken/pi-auto-model-prompts`、`@shelken/pi-guard`；当前没有私有 git 插件依赖（`omp-antigravity-bridge` 在 `sandboxExclude` 被排除）
- `sync-repair` 清单未变时仍恢复缺失插件，删除额外插件和旧登记表
- `sync-tools` 登记的 Nix 与 mise 工具在上下文内可用
- `ctx-install` 上下文内 `mise trust` 与 `mise install` 安装项目工具，写入宿主共用层，新上下文仍可用
- `ctx-prefer-offline` 上下文内 `MISE_PREFER_OFFLINE=1`、无 `MISE_OFFLINE`：已装的 `latest` 大版本列表工具不会因联网查询拖慢启动，OMP 仍能正常调用模型

## How to get to it (user POV)

- 宿主运行 `sb sync`
- 新建主 VM 时自动执行一次；VM 重建（上限变化）和复用已有 VM 都不执行

## Driving it with verify.sh

Preconditions:

- 首次启动已完成
- 共用层目录 `M=$(yq -r .mise.host_dir "$WORK/sb-config.yaml")`（来自 `_mise-layer.nix`），harness 不隔离它，下面的 `sb sync` 写的是真实共用层

- **重复 sync。** 运行 `$V run sync1 -- $V sb sync & $V run sync2 -- $V sb sync & wait`。`sync1.rc` 与 `sync2.rc` 都是 `0`，两份 `.out` 或 `.err` 含「工具与插件补齐成功」。mise 不重复下载已安装工具，Bun 缓存目录保留
- **恢复插件。** 运行 `$V msb exec sb-main -- bash -c 'p=/data/xdg/data/omp/plugins; rm -rf "$p/node_modules/@shelken/pi-auto-model-prompts"; mkdir -p "$p/node_modules/hand-installed"; printf "{}\n" > "$p/omp-plugins.lock.json"'`，再运行 `$V run sync-repair -- $V sb sync`。`sync-repair.rc` 为 `0`。运行 `$V msb exec sb-main -- bash -c 'p=/data/xdg/data/omp/plugins; for d in @dietrichgebert/ponytail @shelken/copy-cut @shelken/pi-auto-model-prompts @shelken/pi-guard; do test -d "$p/node_modules/$d" || exit 1; done; test ! -e "$p/node_modules/hand-installed" && test ! -e "$p/omp-plugins.lock.json"'`，退出码为 `0`（四个依赖目录都在，额外插件与旧登记表被删除）。本项在测试 VM 的数据卷中执行，不修改共用下载缓存
- **终端里 sync。** 不能假定 stdin 是终端，验证 pty 固定用 `script -q /dev/null ...`：运行 `script -q /dev/null $V sb sync`，退出码为 `0`，输出含「工具与插件补齐成功」，不含「`--stream` requires piped stdin」。再运行 `script -q /dev/null bash -c "$V sb run echo hi | cat"`，输出含 `hi`，不含同一报错
- **工具可用。** 运行 `$V run tools -- $V sb run bash -c 'for c in rg fd jq gh node python3 uv omp pi bun mise git; do echo "$c: $($c --version 2>&1 | head -1)"; done'`。`tools.out` 恰好 12 行，每行 `<名字>: ` 之后是版本号，没有 `not found`。这份名单是 mise 登记表加基础工具的子集，增删登记项时同步检查
- **上下文内装项目工具。** 在测试项目写 `mise.toml`：`[tools]` 下 `shfmt = "3.10.0"`，`[env]` 下 `SBTEST = "hello"`。运行 `$V run ctx-install -- $V sb run bash -c 'mise trust && mise install && shfmt --version'`，`ctx-install.rc` 为 `0`，`.out` 含 `v3.10.0`；宿主 `ls "$M/data/installs/shfmt/3.10.0"` 退出码为 `0`。再运行 `$V run ctx-reuse -- $V sb run bash -c 'mise env | grep SBTEST; shfmt --version'`，`.out` 含 `SBTEST=hello` 与 `v3.10.0`（信任与安装跨上下文保留）。结束后运行 `$V msb exec sb-main -- bash -c '. /run/sandbox-config/current/guest-env.sh; mise uninstall shfmt@3.10.0'` 并删除 `mise.toml`
- **上下文内 mise 优先离线。** 运行 `$V run offline-flag -- $V sb run bash -c 'echo PREFER=$MISE_PREFER_OFFLINE OFFLINE=${MISE_OFFLINE:-unset}'`，`.out` 为 `PREFER=1 OFFLINE=unset`。再在测试项目写 `mise.toml`：`[tools]` 下 `mc = "latest"`，先运行 `$V sb run bash -c 'mise trust && mise install'` 装好 mc，再运行 `$V run ctx-offline -- $V sb run omp --model="$MODEL" -p '只回复 OK'`。`ctx-offline.rc` 为 `0`，`.out` 为 `OK`，`.out` 与 `.err` 都不含「timed out」。结束后运行 `$V msb exec sb-main -- bash -c '. /run/sandbox-config/current/guest-env.sh; mise uninstall mc'` 并删除 `mise.toml`

## Gotchas

- `sb sync` 与上下文内的 `mise install` 都写真实共用层；为测试装的工具（`shfmt`、`mc`）在结束时卸载，不要留下测试工具
- 当前没有私有 git 插件依赖（`omp-antigravity-bridge` 在 `sandboxExclude` 被排除）；未来若出现私有依赖，安装失败时 `sb sync` 的 `rc` 非零（guest 侧 `sync-guest.sh` 设 `SB_POSTINSTALL_STRICT=1`，`exit 1`；宿主激活不设这个变量，只警告）。bun 对私有 git 依赖可能先打几行 `Authentication failed`，再通过 `gh auth git-credential` 重试；最终 `rc` 为 `0` 且插件目录有内容时可忽略这些行
- 验证终端行为时必须用 `script -q /dev/null <命令>` 分配 pty；不能假定 stdin 是终端，这类 bug 测不出来
