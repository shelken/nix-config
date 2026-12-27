---
name: update-owned-inputs
description: 更新自己维护的 flake input（如 secrets.nix），包括先修改上游再同步本仓库的场景
---

# 更新自有 input

1. 从 `flake.nix` 确认 input 名、上游仓库和跟踪的分支或版本。目标版本已在上游时，直接进入第 3 步
2. 需要改上游时，在 `~/Code` 下按远程地址定位仓库。按上游规范修改、验证并提交推送。若依赖合并或发布工作流，等目标版本可用后再同步
3. 回到本仓库。若 `flake.nix` 固定了版本，先更新该声明。执行 `just upp <input>`，确认 `flake.lock` 锁定目标版本，差异仅涉及该 input 和必要的关联依赖。保留用户已有改动，避免手改锁文件
4. 按影响范围做最小验证，通过后提交本次变更。仅在用户明确授权相应操作后，才运行 Home Manager 或系统构建与切换命令
