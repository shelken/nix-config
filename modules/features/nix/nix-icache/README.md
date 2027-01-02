# nix-icache

内网缓存（icache 镜像 + niks3 自建，priority 30 排在 icache 10/11 之后）仅内网可达，写死在全局配置会导致外网失败或回退慢。Darwin 由 `nix-icache on/off` 动态管理 Nix、mise、Homebrew 与 npm 覆盖文件；常驻内网的 NixOS 主机经 `nix-icache-system` 写入系统 `nix.settings`，`anywhere-install` 按目标主机配置生成安装环境 `nix.conf`

## 设计要点与注意事项

- `substituters` 用覆盖语义把 icache 拼在系统源最前（icache 透传上游 Priority，用 `extra-substituters` 追加到末尾无法优先命中）
- 开启时将用户级 `builders-use-substitutes` 覆写为 `false`（系统层 `nix-settings.nix` 仍为 `true`），让本机先经 icache 拉取再推远端 builder
- mise 规则只写 `~/.config/mise/conf.d/icache.toml`（不写进 HM 静态配置），因 mise 改写后下载失败不回退原站
- Homebrew 同时写 `~/.config/homebrew/brew.env` 与 `~/.homebrew/brew.env`，因 `nix-darwin` 跑 `brew bundle` 时未设 `XDG_CONFIG_HOME`
- npm 静态基础配置经 `NPM_CONFIG_GLOBALCONFIG` 指向 `~/.config/npm/base.npmrc`（供 `npm` 读取），`~/.npmrc` 留给 `nix-icache` 动态写删 `registry`（供 `npm`、`pnpm` 与 `bun` 读取）；同时写删 `~/.config/npm/icache.npmrc` 专供沙箱 `sb` 读取，避免误读用户自定义的 `~/.npmrc`
- 远端装机传 `--no-use-machine-substituters`，防止 `nixos-anywhere` 把本机源追加进 `extra-substituters`，改为求值目标主机配置写入目标机 root 的 `~/.config/nix/nix.conf`
- 首次 switch 写入 `/etc/nix/nix.custom.conf` 后需执行 `sudo launchctl kickstart -k system/systems.determinate.nix-daemon` 才生效；以 root 运行的 Nix 命令不读普通用户的 `icache.conf`
- niks3 读端随同一开关进出：`icache.conf` 同时写 `extra-trusted-public-keys`，NixOS 系统层写 `trusted-public-keys`；写端（NixOS `post-build-hook` 在 `modules/features/nix/nix-niks3/default.nix`，Darwin 手动 `just cache-push` 在 `justfile`）均按 `allowSubstitutes` / `preferLocalBuild` / `outputHash` / `buildCommand` 过滤本机编译产物、不推整系统闭包、不创建 `pin`（按所传包运行时闭包上传，靠服务端定时 GC 回收），token 只发 homelab-1、yuuko-k8s、mio
