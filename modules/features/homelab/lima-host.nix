# 系统侧：以 root 常驻的桥接网卡 socket_vmnet，供 Lima 实例经 socket 路径连接（非托管模式）；
# 托管模式要求二进制整条路径归 root 且组不可写，/nix/store 做不到，所以由 launchd 常驻。
{ config, ... }:
{
  flake.modules.darwin.homelab.imports = [ config.flake.modules.darwin.lima-host ];

  flake.modules.darwin.lima-host =
    {
      lib,
      pkgs,
      myvars,
      ...
    }:
    let
      inherit (myvars.socketVmnet) interface socket;
      name = "socket_vmnet.bridged.${interface}";
    in
    {
      options.shelken.limaHost = {
        node = lib.mkOption {
          type = lib.types.str;
          example = "sakamoto-k8s";
          description = "宿主承载的 Lima 节点：nixosConfigurations 里的名字，也是 Lima 的实例名";
        };
        externalDisk = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "/Volumes/sakamoto-data";
          description = ''
            实例依赖的外接盘挂载点。设置后：自启动前先检查它已挂载，
            ~/.lima/_disks 指向盘上的 k8s/lima/_disks
          '';
        };
      };

      config = {
        environment.systemPackages = [ pkgs.socket-vmnet ];

        launchd.daemons.socket-vmnet.serviceConfig = {
          Label = "io.github.lima-vm.${name}";
          ProgramArguments = [
            "/bin/sh"
            "-c"
            "/bin/wait4path /nix/var/nix/profiles/system/sw/bin/socket_vmnet && exec /nix/var/nix/profiles/system/sw/bin/socket_vmnet --vmnet-mode=bridged --vmnet-interface=${lib.escapeShellArg interface} ${lib.escapeShellArg socket}"
          ];
          UserName = "root";
          RunAtLoad = true;
          KeepAlive = true;
          # 日志放平，launchd 不会替 /var/log 下的子目录建目录
          StandardOutPath = "/var/log/${name}.stdout";
          StandardErrorPath = "/var/log/${name}.stderr";
          ProcessType = "Interactive";
        };
      };
    };

  flake.modules.homeManager.lima-host =
    {
      config,
      lib,
      osConfig,
      pkgs,
      myvars,
      self,
      ...
    }:
    let
      inherit (osConfig.shelken.limaHost) node externalDisk;
      inherit (myvars.socketVmnet) socket;

      brewBin = "${osConfig.homebrew.prefix}/bin";

      # 节点只给数据，YAML 在宿主上用 darwin 的 pkgs 生成：直接用节点的 build 产物要 aarch64-linux 的 builder
      limaYaml =
        (pkgs.formats.yaml { }).generate "lima.yaml"
          self.nixosConfigurations.${node}.config.system.build.limaConfig;

      start = pkgs.writeShellApplication {
        name = "lima-host-start";
        text = ''
          log() {
            printf '%s lima-host: %s\n' "$(date '+%F %T')" "$*"
          }

          if [ -e "$HOME/.lima/${node}/no-autostart" ]; then
            log '有维护标记 ~/.lima/${node}/no-autostart，跳过启动 ${node}'
            exit 0
          fi

          ${lib.optionalString (externalDisk != null) ''
            # 盘没挂时 macOS 不保留挂载点；残留的空目录与 /Volumes 同属一个设备，所以比设备号
            mounted() {
              local dev
              dev=$(/usr/bin/stat -f %d "$1" 2>/dev/null) || return 1
              [ "$dev" != "$(/usr/bin/stat -f %d /Volumes)" ]
            }
            if ! mounted ${lib.escapeShellArg externalDisk}; then
              log '外接盘 ${externalDisk} 未挂载，跳过启动 ${node}，挂载后由 StartOnMount 重试'
              exit 0
            fi
          ''}

          socket=${lib.escapeShellArg socket}
          waited=0
          while [ ! -S "$socket" ]; do
            if [ "$waited" -ge 30 ]; then
              log "socket_vmnet 套接字 $socket 等待 30s 仍未就绪，跳过启动 ${node}"
              exit 1
            fi
            sleep 1
            waited=$((waited + 1))
          done

          # 实例已在运行时 limactl 只提示并以 0 退出；否则它在后台起 hostagent、等到就绪后退出
          exec ${brewBin}/limactl start --tty=false ${node}
        '';
      };
    in
    {
      home.file = {
        ".lima/${node}/lima.yaml" = {
          source = limaYaml;
          force = true;
        };
      }
      // lib.optionalAttrs (externalDisk != null) {
        ".lima/_disks".source = config.lib.file.mkOutOfStoreSymlink "${externalDisk}/k8s/lima/_disks";
      };

      # 不用 limactl start --foreground 常驻：Home Manager 改 plist 会 bootout 这个 agent，
      # 常驻的 limactl 会随之退出并带走虚拟机。这里 limactl 把 hostagent 放进自己的进程组后退出，
      # AbandonProcessGroup 再保证 launchd 不会清理遗留进程，所以 agent 重载不会碰到运行中的虚拟机
      launchd.agents.lima-host = {
        enable = true;
        config = {
          Label = "space.ooooo.lima-host";
          ProgramArguments = [ "${start}/bin/lima-host-start" ];
          RunAtLoad = true;
          AbandonProcessGroup = true;
          EnvironmentVariables.PATH = "${brewBin}:/usr/bin:/bin:/usr/sbin:/sbin";
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/lima-host.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/lima-host.log";
        }
        // lib.optionalAttrs (externalDisk != null) { StartOnMount = true; };
      };
    };
}
