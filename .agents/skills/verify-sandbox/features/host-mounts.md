# 宿主共享路径与 Git worktree

`sb.yaml` 的 `shared_paths` 让所有上下文直接访问宿主目录，无需项目 `.sandbox.yaml` 或 `sb trust`；`worktree_root` 为每个 Git 项目创建并挂载 `<worktree_root>/<主仓库名>`，主仓库与现存关联 worktree 自动以读写方式互相挂载。只调整这两项、不改 `mount_roots` 时无需重建主 VM，改动只对新上下文生效

## Sub-features

- `shared-no-trust` 不写 `.sandbox.yaml`、不 `sb trust`，`sb plan` 仍列出共享路径，上下文写入立即回到宿主
- `shared-forms-merge` `shared_paths` 支持普通字符串、`:ro` 与 `{path, readonly}`；同一真实路径只挂载一次，只读优先
- `mount-prune` 权限与最近保留祖先相同的子目录从计划省略；权限不同的子目录单独保留
- `shared-invalid` `shared_paths` 中路径缺失或越出 `mount_roots` 时报错
- `ro-conflict` 只读路径覆盖必须可写的 `project_root` 或 `git_common_dir` 时报错
- `wt-auto` Git 主工作区与所有现存关联 worktree 自动以读写方式挂载，互相可见
- `wt-root-create` 宿主创建并挂载 `<worktree_root>/<主仓库名>`；沙箱内 `git worktree add` 后宿主立即可见，后续上下文自动发现
- `wt-invalid` `worktree_root` 或现存关联 worktree 越出 `mount_roots` 时报错，不创建越界目录
- `mount-no-rebuild` 调整 `shared_paths` 或 `worktree_root` 后 `sb status` 仍为 `consistent`，不重建主 VM

## How to get to it (user POV)

- 在宿主 `~/.config/sb/config.yaml`（本仓库由 `modules/features/ai/sandbox/sb.yaml` 生成）声明 `shared_paths` 与 `worktree_root`，用 `sb plan` 或 `sb plan --json` 查看挂载清单
- 在 Git 项目里直接 `sb run` 或 `omp-sb`：共享路径与关联 worktree 直接可用，不需要项目 `.sandbox.yaml` 或 `sb trust`
- 在沙箱内对 Git 项目执行 `git worktree add`，新工作区宿主立即可见，后续上下文自动挂载；改配置只要不动 `mount_roots` 就不重建主 VM

## Driving it with verify.sh

Preconditions:

- 已 `eval "$($V paths)"` 与 `eval "$($V env)"`，得到 `$WORK`、`$PROJ`、`$EVIDENCE`；`$V paths` 同时也给出 `$SB`
- `$V sb status` 显示 `VM 状态: Running` 与 `上限一致: consistent`
- `yq` 不在 PATH 时，用 `nix shell --no-warn-dirty --inputs-from "$WT" nixpkgs#yq-go -c yq` 运行（`$WT` 为 nix-config 工作树绝对路径）；下文 `yq -i` 均指这个命令

设变量、备份隔离配置，并准备一个能从任意工作目录调 `sb` 的辅助函数（`$V sb` 固定切到 `$PROJ`）：

```bash
REPO_NAME="$(basename "$PROJ")"          # sb-verify-<RUN>
SHARED="$HOME/Code/kaiyuan"
WROOT="$HOME/Code/worktrees/$REPO_NAME"
TM="$HOME/Code/$REPO_NAME-mounts"
OUT="$HOME/$REPO_NAME-outside"
cp "$WORK/sb-config.yaml" "$WORK/sb-config.yaml.bak"
restore_cfg() { cp "$WORK/sb-config.yaml.bak" "$WORK/sb-config.yaml"; }
sb_at() {
  local dir="$1" name="$2"; shift 2
  $V run "$name" -- bash -c 'cd "$1" && env SB_CONFIG="$2" MSB_HOME="$3" MSB_CONFIG_PATH="$4" "$5" "${@:6}"' _ \
    "$dir" "$WORK/sb-config.yaml" "$WORK/msb" "$WORK/msb.json" "$SB" "$@"
}
```

- **默认计划与免信任读写。** 确认 `test ! -e "$PROJ/.sandbox.yaml"`。运行 `$V run hm-plan-default -- $V sb plan --json`，断言：
  ```bash
  jq -e --arg shared "$SHARED" --arg proj "$PROJ" --arg wroot "$WROOT" '
    .approval == "none"
    and (.paths | any((.path == $shared) and (.readonly == false)))
    and (.paths | any((.path == $proj) and (.readonly == false)))
    and (.paths | any((.path == $wroot) and (.readonly == false)))
  ' "$EVIDENCE/hm-plan-default.out"
  ```
  运行 `$V run hm-plan-text -- $V sb plan`，stdout 含 `批准状态: 无 .sandbox.yaml，不需要批准`。宿主写 `echo host-to-guest > "$SHARED/.$REPO_NAME-host"`，运行 `$V run hm-shared-read -- $V sb run cat "$SHARED/.$REPO_NAME-host"`，输出含 `host-to-guest`。再运行 `$V run hm-shared-write -- $V sb run bash -c "echo guest-to-host > '$SHARED/.$REPO_NAME-guest'"`，宿主 `cat "$SHARED/.$REPO_NAME-guest"` 得到 `guest-to-host`。结束后删掉这两个探针文件
- **写法与合并只读优先。** 建目录 `TM` 下的 `data`、`docs`、`obj`、`shared`，并 `ln -s "$TM/shared" "$TM/alias"`。用 `yq` 写 `shared_paths` 为 `data`、`docs:ro`、`{path: obj, readonly: true}`、`shared`、`shared:ro`、`{path: alias, readonly: false}`（路径均为 `$TM` 下绝对路径）。运行 `$V run hm-forms-plan -- $V sb plan --json`：`data` 可写，`docs` 与 `obj` 只读，`$TM/shared` 只出现一次且只读，`$TM/alias` 不单独出现。运行 `$V run hm-forms-ro -- $V sb run bash -c "echo x > '$TM/docs/x'"`，stderr 含 `Read-only file system`；运行 `$V run hm-forms-rw -- $V sb run bash -c "echo ok > '$TM/data/from-guest'"`，宿主读到 `ok`。随后 `restore_cfg`
- **剪枝。** 建 `$TM/tree/same` 与 `$TM/tree/ro`，用 `yq` 写 `shared_paths: ["$TM/tree", "$TM/tree/same", "$TM/tree/ro:ro"]`。运行 `$V run hm-prune -- $V sb plan --json`：计划含 `$TM/tree`（可写）与 `$TM/tree/ro`（只读），不含 `$TM/tree/same`。随后 `restore_cfg`
- **共享路径非法。** 建 `mkdir -p "$OUT"`。用 `yq` 把 `shared_paths` 设为 `["$TM/missing"]`，运行 `$V run hm-shared-missing -- $V sb plan --json`：`rc` 为 `1`，stderr 含 `shared_paths 中声明的额外路径不存在`。再设为 `["$OUT"]`，运行 `$V run hm-shared-outside -- $V sb plan --json`：`rc` 为 `1`，stderr 含 `shared_paths 中额外路径` 与 `超出能力上限 (未落在 mount_roots 内)`。随后 `restore_cfg`
- **只读冲突。** 用 `yq` 设 `shared_paths: ["$HOME/Code:ro"]`（`$HOME` 用 `strenv(HOME)` 展开），运行 `$V run hm-ro-project -- $V sb plan --json`：`rc` 为 `1`，stderr 含 `只读路径`、`与必须可写的 project_root` 与 `$HOME/Code`。`restore_cfg` 后建一个关联 worktree `LINKED_GC="$TM/conflict-wt"`（宿主 `git -C "$PROJ" worktree add --detach "$LINKED_GC"`），用 `yq` 设 `shared_paths: ["$PROJ:ro"]`，运行 `sb_at "$LINKED_GC" hm-ro-git plan --json`：`rc` 为 `1`，stderr 含 `只读路径` 与 `与必须可写的 git_common_dir`。随后 `git -C "$PROJ" worktree remove --force "$LINKED_GC"` 并 `restore_cfg`
- **关联 worktree 自动互见。** `restore_cfg` 后建 `LINKED="$TM/linked"`（宿主 `git -C "$PROJ" worktree add --detach "$LINKED"`），在 `$LINKED/linked.txt` 写入 `from-linked`。运行 `$V run hm-auto-plan-main -- $V sb plan --json`：计划含 `$PROJ` 与 `$LINKED` 且都可写。运行 `sb_at "$LINKED" hm-auto-plan-linked plan --json`：`.project_root` 为 `$LINKED`，计划仍含 `$PROJ` 与 `$LINKED`。运行 `$V run hm-auto-main-reads -- $V sb run cat "$LINKED/linked.txt"` 输出 `from-linked`；运行 `sb_at "$LINKED" hm-auto-linked-reads run cat "$PROJ/README.md"` 输出含 `sb verify`。随后 `git -C "$PROJ" worktree remove --force "$LINKED"`
- **worktree_root 创建与新工作区发现。** `restore_cfg` 后删掉测试仓库对应的 `$WROOT`（此时无关联 worktree）以确认由后续计划重新创建。在沙箱内运行 `$V run hm-wt-add -- $V sb run git worktree add -b verify-wt "$WROOT/topic"`，宿主立即可见 `$WROOT/topic`。运行 `$V run hm-wt-commit -- $V sb run bash -c "cd '$WROOT/topic' && echo hi > probe.txt && git add probe.txt && git -c user.name=verify -c user.email=verify@localhost commit -qm probe"`，宿主 `cat "$WROOT/topic/probe.txt"` 输出 `hi`。运行 `$V run hm-wt-next -- $V sb run cat "$WROOT/topic/probe.txt"` 输出 `hi`。运行 `$V run hm-wt-plan -- $V sb plan --json`，断言 `.paths` 含 `$WROOT` 且可写；`$WROOT/topic` 与父目录 `$WROOT` 权限相同会被剪枝省略，不单独列出，它的可用性已由前一步 `hm-wt-commit` 与 `hm-wt-next` 证明。随后 `git -C "$PROJ" worktree remove --force "$WROOT/topic"` 并 `git -C "$PROJ" branch -D verify-wt`
- **worktree 越界。** `restore_cfg` 后用 `yq` 把 `worktree_root` 设为 `"$OUT/trees"`，运行 `$V run hm-wt-root-outside -- $V sb plan --json`：`rc` 为 `1`，stderr 含 `worktree_root 中额外路径` 与 `超出能力上限 (未落在 mount_roots 内)`，且 `test ! -e "$OUT/trees"`。`restore_cfg` 后创建越界关联 worktree（宿主 `git -C "$PROJ" worktree add --detach "$OUT/linked"`），运行 `$V run hm-wt-linked-outside -- $V sb plan --json`：`rc` 为 `1`，stderr 含 `git worktree` 与 `mount_roots`。随后 `git -C "$PROJ" worktree remove --force "$OUT/linked"` 并 `restore_cfg`
- **调整不重建。** `restore_cfg` 后运行 `$V run hm-status-before -- $V sb status`。用 `yq` 同时改 `shared_paths` 为 `["$TM/data"]`、`worktree_root` 为 `"$TM/trees"`，运行 `$V run hm-status-after -- $V sb status`。前后两份 stdout 都含 `VM 状态: Running` 与 `上限一致: consistent`。随后 `restore_cfg` 并运行 `$V run hm-status-restored -- $V sb status`，仍为 `consistent`
- **清理。** `restore_cfg`，删除 `"$WORK/sb-config.yaml.bak"`；对 `"$TM/linked"`、`"$TM/conflict-wt"`、`"$WROOT/topic"`、`"$OUT/linked"` 逐个 `git -C "$PROJ" worktree remove --force`（不存在时忽略），`git -C "$PROJ" branch -D verify-wt`（不存在时忽略），最后 `rm -rf "$TM" "$OUT"`

## Gotchas

- 沙箱里 `~` 是 `/root`，不是宿主家目录。宿主路径要写完整绝对路径（如 `/Users/<用户>/Code/...`），或从项目根写相对路径（如 `../worktrees/sb-verify-default/topic`）；不要把宿主 `~/Code/...` 原样当 guest 路径
- `worktree_root` 只在 Git 项目解析计划时创建 `<worktree_root>/<主仓库名>`；`sb plan` 与 `sb plan --json` 也会在宿主创建该目录，即使不启动上下文
- 无需先跑 `sb plan`：`sb run` / `omp-sb` 启动上下文同样解析计划并创建 `<worktree_root>/<主仓库名>`；反过来也要记住 `sb plan` 本身有创建目录的副作用
- 所有现存关联 worktree 的路径都必须在 `mount_roots` 内，否则整个项目的计划解析失败；主仓库在 `mount_roots` 内不代表它的关联 worktree 也在
- `verify.sh cleanup` 会删除测试仓库对应的 `$HOME/Code/worktrees/<repo>`，但不会清理驱动时自建的 `$TM`、`$OUT` 等临时目录；按 Driving 末尾手动清理
- 修改的是隔离配置 `$WORK/sb-config.yaml`，不是仓库里的 `sb.yaml`；调整 `shared_paths` 或 `worktree_root`（`mount_roots` 不变）不重建主 VM，但只对新上下文生效，结束后恢复配置
- 同一真实路径只挂载一次且只读优先：指向同一路径的符号链接别名也会合并，不能靠别名再声明可写
