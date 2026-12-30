{ inputs, ... }:
{
  flake.modules.nixos.k3s-nvidia-vgpu =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      vgpuPkgs = import inputs.nixpkgs-vgpu {
        inherit (pkgs.stdenv.hostPlatform) system;
        config.allowUnfree = true;
      };
      vgpuGlibc = lib.getLib vgpuPkgs.glibc;
      hostGlibc = lib.getLib pkgs.glibc;
    in
    {
      imports = [ inputs.vgpu4nixos.nixosModules.guest ];

      # GRID 17.6 是已停止维护的 550 驱动，编不过 6.15 以后的内核；硬件是 Pascal 消费卡，
      # 整卡直通不可用、vGPU 无法再升级。6.12 LTS 维护到 2028-12，之后这套硬件的 vGPU 路线到头
      boot.kernelPackages = vgpuPkgs.linuxPackages_6_12;
      hardware.nvidia = {
        # EXTERNAL: vgpu4nixos 仅通过主系统 nixpkgs.overlays 挂出 grid_17_6，其实际派生由 vgpu4nixos 内部的 inputs.nixpkgs（nixpkgs-vgpu）与 config.boot.kernelPackages.kernel 构建
        package =
          (pkgs.linuxPackages.nvidiaPackages.grid_17_6.override {
            disable32Bit = true;
          }).overrideAttrs
            (
              finalAttrs: prevAttrs: {
                nativeBuildInputs = builtins.filter (
                  p:
                  !builtins.elem (p.pname or "") [
                    "rustc"
                    "rust-bindgen-unwrapped"
                  ]
                ) (prevAttrs.nativeBuildInputs or [ ]);
                passthru = prevAttrs.passthru // {
                  mod = finalAttrs.finalPackage.bin;
                };
              }
            );
        open = false;
        nvidiaSettings = false;
        videoAcceleration = false;
      };
      # NixOS 只有声明了 nvidia 视频驱动才会构建并加载内核模块
      services.xserver.videoDrivers = [ "nvidia" ];
      boot.blacklistedKernelModules = [ "nouveau" ];

      # nvidia-gridd 由 vgpu4nixos 提供；授权令牌由 fastapi-dls 签发，启动时从这个固定路径读取
      # gridd 只认 744（NVIDIA 授权文档的要求）；sops 默认的 0400 会被当成 Unreadable，节点一直未授权
      sops.secrets.nvidia-client-token = {
        path = "/etc/nvidia/ClientConfigToken/client_configuration_token.tok";
        mode = "0744";
      };

      hardware.nvidia-container-toolkit = {
        enable = true;
        # device plugin 经 NVIDIA_VISIBLE_DEVICES 传 GPU UUID，cdi 模式按名字在规格里找设备
        device-name-strategy = "uuid";
        extraArgs = [
          "--config-search-path"
          "/etc"
          "--config-search-path"
          "${lib.getLib config.hardware.nvidia.package}/share"
        ];
        # EXTERNAL: vgpu4nixos 将降频 nixpkgs-vgpu 的 glibc 加载器写入 nvidia-smi 等二进制；两套 glibc 路径分离时补挂到 CDI 容器，避免容器内找不到加载器
        mounts = lib.optionals ("${vgpuGlibc}" != "${hostGlibc}") [
          {
            hostPath = "${vgpuGlibc}/lib";
            containerPath = "${vgpuGlibc}/lib";
          }
          {
            hostPath = "${vgpuGlibc}/lib64";
            containerPath = "${vgpuGlibc}/lib64";
          }
        ];
      };
      # 默认 auto 模式在创建容器时现场生成 CDI 规格，靠 ldcache 找驱动库，NixOS 上找不到；
      # 改用 cdi-generator 预先生成的 /var/run/cdi 规格。nixpkgs 只在启用 docker 时写这份配置
      environment.etc."nvidia-container-runtime/config.toml".text = ''
        [nvidia-container-runtime]
        mode = "cdi"
      '';
      # k3s 发现 PATH 里的 nvidia-container-runtime 时，自动加一个名为 nvidia 的 containerd runtime，
      # 与集群 RuntimeClass 的 handler 同名，集群清单不用改
      systemd.services.k3s.path = [
        (lib.getOutput "tools" config.hardware.nvidia-container-toolkit.package)
      ];

      shelken.impermanence.directories = [ "/var/lib/nvidia" ];
    };
}
