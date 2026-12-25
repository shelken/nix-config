# comin

同构机群防自编译链并发：先驱机无延迟 build 并经 post-build-hook 把产物逐环传进 niks3，跟随机以 `shelken.comin.buildDelay`（buildConfirmer auto 模式）确定性延迟 build、开编时直接 substitution，避免多台同时下载编译链重复编译（不用错峰轮询、分支门控或 distributedBuilds）。

## 轮换 `comin/github-pat`

各 `comin` 主机（见 [hosts/README.md](../../../../hosts/README.md)）共享 `secrets.nix/sops/secrets/comin.yaml` 的只读 PAT，1Password 的 `op://Secrets/nix-secrets-ro/credential` 保留同值副本供新机引导。轮换须保留双 PAT 重叠期，避免主机同时失去拉取 `secrets` 权限：

1. 在 GitHub 生成新只读 PAT（旧 PAT 暂不吊销）
2. 更新 `secrets.nix/sops/secrets/comin.yaml` 中的 `comin/github-pat` 与 1Password `op://Secrets/nix-secrets-ro/credential`，推送 `secrets.nix`
3. 在本仓库执行 `just upp secrets` 并推送 `main`
4. 等待各 `comin` 主机自动切换（离线主机执行 `just deploy <主机>`），确认全部生效后在 GitHub 吊销旧 PAT

旧 PAT 若已提前失效，`comin` 无法自行拉取新密文，在本机更新 `secrets` 后对受影响主机执行 `just deploy <主机>` 恢复
