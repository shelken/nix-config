# Darwin system switch

Darwin system switch 让用户通过 `just sw` 构建并激活完整机器配置，更新 system generation、系统服务、设置和内嵌 Home 激活结果

## Sub-features

- `darwin-switch-authorized` 仅在任务明确授权完整系统变更时运行
- `darwin-switch-command` 运行仓库公开的 `just sw` 入口
- `darwin-switch-generation` current-system 与 system profile 指向本次构建结果
- `darwin-switch-home` 运行系统内嵌 Home activation
- `darwin-switch-side-effects` 从系统或用户入口确认目标行为

## How to get to it (user POV)

- 在仓库根目录运行 `just sw`
- 需要回滚时仓库提供 `just rollback`，它是新的系统变更，必须单独授权

## Driving it with Bash

Preconditions:

- 任务明确授权完整 Darwin switch
- `verify.sh doctor` 输出 `doctor=ok`，将其 `host` 字段设为 `HOST_ATTR`，后续命令显式使用该主机
- `VERIFY_HOST="$HOST_ATTR" ./.agents/skills/verify-nix-config/scripts/verify.sh darwin-build` 成功，完整 diff 已审查且没有无法归因的系统变化
- 当前没有其他 system/Home switch 正在运行
- sudo 凭据与交互终端可用

- **创建 proof 目录。** 设置 `EVIDENCE_DIR=${TMPDIR:-/tmp}/verify-nix-config-evidence/<run-id>-darwin-switch` 并创建目录
- **记录前态。** 运行 `.agents/skills/verify-nix-config/scripts/verify.sh snapshot "$EVIDENCE_DIR/before-links.txt"`
- **运行真实入口。** 在交互式 Bash 中执行 `set -o pipefail; just --set profile "$HOST_ATTR" sw 2>&1 | tee "$EVIDENCE_DIR/transcript.log"`。紧接着保存 `PIPESTATUS[0]` 到退出码证据，要求为 `0`
- **记录后态。** 运行 `verify.sh snapshot "$EVIDENCE_DIR/after-links.txt"`。快照里的 symlink 只解一跳（如 `system-560-link`），要判断「指向本次构建结果」，再对 `/run/current-system` 与 `/nix/var/nix/profiles/system` 各 `readlink -f` 一次，两者都应等于本次 `darwin-build` 的 toplevel。Home profile/current-home 必须指向系统内嵌的 Home 结果；重复应用同一配置无需产生新路径
- **确认副作用。** 通过变更对应的真实入口查询系统设置、launchd 服务、Home 文件或 CLI，输出写入 `$EVIDENCE_DIR/side-effects.txt`
- **确认同源。** switch 后运行 `VERIFY_HOST="$HOST_ATTR" ./.agents/skills/verify-nix-config/scripts/verify.sh doctor`，要求两个 Home drvPath 相同

## Gotchas

- 此入口会应用工作树中的全部系统改动，目标 feature 构建成功不能替代完整 diff 审查
- switch 可能需要 sudo 和 launchd，不能放入无交互后台进程
- Homebrew、系统 LaunchDaemon 与系统设置只由完整 switch 应用，`just hm` 无法验证这些副作用；Home Manager 自己会写用户级偏好和 `~/Library/LaunchAgents`，这些在 `just hm` 里就会变
- 完整 switch 会执行 `brew bundle --force-cleanup`：本仓库 `cleanup = "uninstall"`（`hosts/mio/default.nix`），所有不在生成的 Brewfile 里的 Homebrew 包都会被卸载。预览用 `HOMEBREW_NO_AUTO_UPDATE=1 brew bundle cleanup --file="$(nix path-info --recursive <待 switch 的 toplevel> | grep Brewfile | head -1)"`，不带 `--force` 只列清单、不卸载；没有包会被卸载时没有任何包名输出（实测只有与清单无关的 tap 警告）。不带 `HOMEBREW_NO_AUTO_UPDATE=1` 它会先更新 Homebrew 自身。`brew-diff`（由 `homebrew.nix` 提供）读的是 `/run/current-system` 的 Brewfile，即当前已应用的，不是待 switch 的那份
- 自动 rollback 不属于 cleanup；失败时保留 proof，先诊断再决定是否经授权回滚
