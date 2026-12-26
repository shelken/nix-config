# k3s-nvidia-vgpu

PVE 虚拟机里的 NVIDIA vGPU guest 驱动（GRID 17.6，经 [vgpu4nixos](https://github.com/shelken/vgpu4nixos)）加 k3s `nvidia` 运行时，仅 `homelab-1` 导入

## 约束与取舍

- 宿主物理卡为 Pascal 消费卡（GTX 1050 Ti Mobile），整卡直通报错 `no device found` 不可行，只能解锁跑 vGPU 17.x
- 不升级 vGPU：18 已 EOL，19 对 Pascal 不可靠，20 起无法解锁
- 17.6 驱动（550 系列，无 `vgpuPatcher` 支持）编不过 6.15+ 内核，内核锁死 `linuxPackages_6_12`（维护至 2028-12）
- 6.12 内核与 `vgpu4nixos` 驱动经独立降频输入 `nixpkgs-vgpu`（追踪 `nixos-unstable`）构建，不随日常 `just up` / `just up-check` 触发闭源驱动重编；用户态 `nvidia-container-toolkit` 与 `hardware.graphics` 仍走主 `nixpkgs`
- Renovate 每月 1 号为 `nixpkgs-vgpu` 开独立 PR（手动合并）；如需提前同步，修改 `flake.nix` 中 `nixpkgs-vgpu` 的 rev 后执行 `just upp nixpkgs-vgpu`
- 禁止在 PVE 宿主运行 `nvidia-smi` 等 nvidia 命令，会卡死
