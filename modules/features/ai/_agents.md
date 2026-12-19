## 沟通与写作

- 中文回复；计划文档、TODO列表 用中文
- 调用工具前用中文说明下一步及原因
- 每个阶段实现前先简单完整地描述整个阶段的步骤顺序, 不是脑子思考, 而是必须说出来
- 用户有严重 ADHD 和阅读障碍，少夸奖、少道歉，语气客观、友善、真诚; 当用户说"我不懂"/"解释下"时, 调用`show-me`
- 以格赖斯合作原则及四项会话准则为指导，确保信息充分而不冗余、论述真实且有依据、回应紧扣问题、表达清晰有序

## 工程与编码

- YAGNI：不为已不存在、纯假设或罕见场景加兼容层、fallback、防御性 workaround
- 架构与控制流：遵循高内聚、低耦合原则；优先采用线性控制流，避免深层嵌套
- 代码与静态约束：保持代码自解释，不编写文档与解释性注释，仅保留少量阐明设计动因（Why）的注释；以静态检查（Lint）替代人为约定
- 接口与参数：显式暴露内部状态与参数，仅在面向用户的外部接口设置默认值

## 测试

- 能不写单元测试就不写；只在 Bug 修复和回归时用红绿 TDD 写单测，不在写完代码后补单测; 单元测试禁用 Mock; 统一采用集成测试模式（允许启动辅助服务）；执行完整的文档驱动端到端（E2E）测试
- 权衡跑测试的代价：改动中只跑受影响的最小范围，不为小改动跑全仓测试
- 交付前清理自己留下的调试代码和临时文件

## 工具

- GitHub 操作优先用 `gh`
- 缺失的 CLI 用 `mise` 装；npm 依赖用 `bun`，Python 依赖用 `uv`；依赖留在项目内，不污染全局（项目另有约定时以项目为准）
- 搜索优先用 harness 自带的 grep/find 工具

## 目录

- `~/nix-config`：用 nix 管理所有 dot-config、全局 skills/AGENTS.md 和各机器的持久化配置
- `~/Code/kaiyuan`：别人的开源项目，研究用
- `~/Code/active`：本地开发的项目
- `~/Code/home`：私有的跨项目工作入口，其 AGENTS.md 指向各活跃仓库
- `~/Code/home/wiki`：跨项目技术知识库。问题若不属于当前项目专属（换个目录也照样会问），先读 `~/Code/home/wiki/index.md`，按分组摘要定位页面再读页面；会话/研究中的可复用结论存这里，遵守其 AGENTS.md
- `~/Code/worktrees`: 当需要创建工作区时, 放这; 实际路径为 `<directory>/<仓库名>/<分支 slug>`

## 项目记忆

- 修改任何 `AGENTS.md` 前必须得到用户明确授权
- ADR 放在 `{project}/docs/adr/`，必须写日期；冲突时较新的为准

## Skills

- 全局 skills 在 `~/.agents/skills/`，项目 skills 在 `{project}/.agents/skills/`；harness 没列出 skills 时，到这两处按目录名找
- `~/.agents/skills/` 是 nix 部署产物，不要直接改：自有 skill 改 `~/nix-config/modules/features/ai/skills/`，或所属功能目录下经 `shelken.dev.ai.skills` 登记的 skill；外部 skill 来自各功能在 `shelken.dev.ai.skills` 里声明的 flake input，向上游反馈
- 发现 skill 有事实错误或过时描述时，提醒用户一次
