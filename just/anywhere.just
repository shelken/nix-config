set working-directory := '..'
set positional-arguments := true

[doc('下载并缓存 nixos-anywhere 的 kexec 安装环境，stdout 只输出路径；传 --url 时只输出下载地址')]
kexec-cache *args:
    @{{ justfile_directory() }}/utils/script/just/kexec-cache.sh "$@"

# 与 flake 的 systemd 同一发布线：disko 用目标系统的 udevadm settle，安装环境太旧时分区链接来不及出现（见 hosts/vps/vps-cc/README.md）
kexecRelease := "nixos-26.05"

[doc('阶段一：把目标 kexec 进安装环境，磁盘不动；主机声明 system.build.kexecTarball 时在目标机构建并启动，否则拉通用镜像；target 可带用户前缀（默认 root@）；加 --remote-download 由目标机直下；卡重连时 Ctrl-C')]
kexec host target *args:
    @KEXEC_RELEASE={{ kexecRelease }} {{ justfile_directory() }}/utils/script/just/anywhere-kexec.sh "$@"

[doc('按声明的持久化白名单提取随装目录（支持 --ssh-port 与离线 --source-root）')]
extract-extra *args:
    @{{ justfile_directory() }}/utils/script/just/anywhere-extract-extra.sh "$@"

[doc('阶段二：自动从 age.yaml 注入主机私钥、按易失根配置重定位 extra-files、写好安装环境 substituters，再 disko、install、reboot')]
install host target extra="":
    @{{ justfile_directory() }}/utils/script/just/anywhere-install.sh "$@"
