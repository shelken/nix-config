# stub-secrets

无 `secrets.nix` 权限的机器或 agent 做语法与模块求值校验时使用的最小假值，决策见 #580。默认部署路径不变，仍指向真实 secrets input。

用法：

```sh
nix eval --override-input secrets path:./tests/stub-secrets .#devShells.aarch64-darwin.default
```

CI 的 `eval` job 用此 stub 全量求值全部主机的 `config.assertions` 与 IFD 检查，见 `.github/workflows/lint.yml`。

限制：`sops/secrets/` 下只有内容为 `{}` 的空 YAML 路径占位，用于让 `mylib.mkSopsFile` 的路径检查通过，从而支持整机 `drvPath` 与 IFD 求值；不含任何真实密文，实际构建与激活仍需真实 secrets。网络字段为占位假值。新增 secretVars 键、per-host network 字段或 `mkSopsFile` 引用时同步补此处。
