---
name: issue-policy
description: Issue/PR 的读取与 Issue 的创建、关闭规范（状态核对、项目确认、清单复核）。读取项目的 Issue/PR，或创建、关闭 Issue 前使用。
---

## 阅读 Issue / PR

- 先确认当前状态：open、closed 或 merged
- 处理已有 Issue 时，同时阅读正文与评论，重点看前几条评论和项目拥有者的回复
- gh issue view 同时带 --comments 和 --json 会报错

## 创建与关闭 Issue

涉及他人的公开仓库时，先阅读 `gh-open-policy`

### 创建

- 给自己的项目创建 Issue 前，确认所属项目和 remote，并核实 remote 归属于 `shelken`
- 自己的项目没有特别约定时，使用中文
- 正文和评论只引用与当前 Issue 有关的 Issue
- 创建后展示 Issue 链接并说明对应问题，方便用户直接访问
- 自己项目引用别人项目(任何链接)时, 默认避免触发GitHub的关联
- 创建issue时默认不应该有操作步骤或者验收步骤, 一般留给执行者来评论; issue如果涉及用户需求, 将需求检查清单通过checklist形式列出来

### 关闭

- 关闭非 agent 发起的本人仓库 Issue 且需留关闭说明时，先用 `gh issue comment` 以 agent 身份说明，再执行不带 `-c` 的 `gh issue close`；agent 发起的 Issue 可直接 `gh issue close`，由 `agent-gh` 自动切换身份
