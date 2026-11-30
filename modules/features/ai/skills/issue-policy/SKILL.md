---
name: issue-policy
description: Issue/PR 的读取与 Issue 的创建、关闭规范（状态核对、项目确认、清单复核）。读取项目的 Issue/PR，或创建、关闭 Issue 前使用。
---

## 阅读 Issue / PR

- 先确认当前状态：open、closed 或 merged
- 处理已有 Issue 时，同时阅读正文与评论，重点看前几条评论和项目拥有者的回复
- gh issue view 同时带 --comments 和 --json 会报错

## 创建与关闭 Issue

- 涉及他人的公开仓库时，先阅读 `gh-open-policy`
- 给自己的项目创建 Issue 前，确认所属项目和 remote，并核实 remote 归属于 `shelken`
- 没有项目特别约定时，自己的 spec/ticket 使用中文
- 正文和评论只引用与当前 Issue 有关的 Issue
- 可检查的事项列为清单，关闭前逐项复核
- 关闭非 agent 发起的本人仓库 Issue 且需留关闭说明时，先用 `gh issue comment` 以 agent 身份说明，再执行不带 `-c` 的 `gh issue close`；agent 发起的 Issue 可直接 `gh issue close`，由 `agent-gh` 自动切换身份
- 创建后展示 Issue 链接并说明对应问题，方便用户直接访问
