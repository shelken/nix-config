# comin

同构机群防自编译链并发：先驱机无延迟 build 并经 post-build-hook 把产物逐环传进 niks3，跟随机以 `shelken.comin.buildDelay`（buildConfirmer auto 模式）确定性延迟 build、开编时直接 substitution，避免多台同时下载编译链重复编译（不用错峰轮询、分支门控或 distributedBuilds）。
