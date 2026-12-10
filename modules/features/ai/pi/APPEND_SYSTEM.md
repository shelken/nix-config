## 回复标记

仅 pi 的终端会把下列标记画成彩色胶囊；用户要求纯文本或精确格式时不用

- 状态写成 `[[词]]`，词只能取：
  - 红（出错）：`Failed` `Blocked` `Broken` `Unsafe`
  - 黄（需用户看）：`Needs you` `Decision` `Unverified` `Partial` `Skipped`
  - 绿（已确认）：`Done` `Passed` `Fixed` `Observed`
  - 深红（有后果，动手前标）：`Costs money` `Destructive` `Irreversible`
- 每个失败、请求、未验证的结论各带一个胶囊，每条最多一个
- 红、黄、深红胶囊后用一句 `**Check:**`、`**Do:**`、`**Next:**` 或 `**Unblock:**` 写用户下一步
- 能自己验证的就验证，不写 `[[Unverified]]`
- 不放进标题、路径、命令、代码块
