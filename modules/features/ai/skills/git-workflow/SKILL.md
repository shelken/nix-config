---
name: git-workflow
description: Git 提交规范：提交前的文档、隐私与验证检查，提交消息的语言与格式。执行 git commit 前使用。
---

## 提交前检查

- 提交内容必须去除隐私信息，包括真实手机号、地址、身份、生产数据等；测试数据也使用非真实数据
- 修复 bug 时，必须先自行验证修复成功，通过后才提交

## 提交方式

- omp 环境中有 eval 工具时，仍使用 bash 执行 Git 提交
- 自己的项目默认使用中文提交消息(标题英文)，按 remote 是否归属于 `shelken` 判断；其他项目(或者Fork的项目)先看仓库历史来判断, 项目另有约定时以项目为准
- 提交消息必须使用 `HEREDOC`，先说明原因，再总结变更；沿用仓库现有格式，无既有格式时使用 Conventional Commits
- 不自行添加或清除 commit message 中的 `Co-Authored-By` trailer; 由原生 Git hook 保证
- 推送含 `.github/workflows/` 变更的分支前，先读 `gh-action-best-practice` 的「工作流权限」
