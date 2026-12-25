---
name: code-context
description: 用 Context7 CLI（`ctx7`）查询外部开源库的文档与源码，支持按 `--tag` 锁定版本
---

## 适用场景

查询外部开源库的文档、Wiki 或指定版本源码：编写代码、验证 API 签名、核查上游实现细节时使用。查私有仓库、Issue/PR、或尚未被 Context7 索引的最新提交时改用 `gh`

## CLI 准备

`ctx7` 由 mise 声明并钉版本。命令不存在时告知用户，不要用 `bun add -g` 或 bunx 自行安装

## 查询顺序

```bash
ctx7 --help
ctx7 library <name> <query>                       # Step 1: 解析 library ID
ctx7 docs <libraryId> <query> --tag <version>     # Step 2a: 查文档/Wiki（可省略 --tag）
ctx7 code <libraryId> <pattern> --tag <tag> -C 5  # Step 2b: 搜源码/定义/引用
ctx7 code <libraryId> --tag <tag> --op read --path "path/to/file#L1-L60"
```

## 注意事项

- Library ID 必须以 `/` 开头，如 `/nlewo/comin`，不能写成 `nlewo/comin`
- `ctx7 docs` / `ctx7 code` 的 ID 必须取自 `ctx7 library` 的结果；直接传库名会失败
- `ctx7 docs` 若无目标版本索引会静默回退到默认分支，注意检查输出顶部的 `Version note`
- 文档摘要不含实现级细节（如隐藏条件、注释、CLI 子命令），核查具体行为时用 `ctx7 code --tag`
