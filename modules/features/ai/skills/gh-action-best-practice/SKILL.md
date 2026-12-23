---
name: gh-action-best-practice
description: GitHub Actions workflow 的编写与排错规范：观察运行状态、工作流权限、依赖与 Annotations。编写或调试 workflow、观察 Action 运行、合并含 workflow 变更的 PR 时使用。
---

## 原则

- 非必要禁用官方 macOS runner(基本排不到资源)

## 运行状态与失败定位

- 观察 Action 进度时，先预估执行时间并设置合理的短超时；超时后立即检查日志，保持 fail-fast
- 临时命令或脚本用轮询探测状态；达到目标状态或确定失败后立即返回结果

## 工作流权限

- 日常 token（Fine-grained PAT）不授予 `Workflows` 与 `Administration` 权限：修改 `.github/workflows/*.yml` 文件本身允许本地编辑和 commit，但**推送含 workflow 变更的提交**、**合并含 workflow 变更的 PR**（`gh-admin pr merge`）、或修改仓库级 Actions 权限/Secrets 时，须通过 **`gh-admin`**（走 1Password 私人 vault 授权；非交互 shell 若报 `promptError`，需由用户在自己终端执行）
- Action 中创建 PR 失败时，使用 `gh-admin` 开启仓库对应权限

  ```bash
  gh-admin api -X PUT repos/:owner/:repo/actions/permissions/workflow \
     -f default_workflow_permissions=read \
     -F can_approve_pull_request_reviews=true
  ```

## 依赖与检查结果

- 所有 Action 的 Annotations 保持无警告；依赖和构建组件使用稳定、受支持的版本
- 禁止对任何action组件使用`latest`这种不显式声明的版本号
