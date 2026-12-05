# cfsm-agent

声明式托管 `huilang-me/cfsm-agent` 探针，将物理宿主、云端主机与旁路由指标单向上报至 CF-Server-Monitor Worker

## 受管主机

- 通过 `darwin.homelab` 自动启用：`sakamoto`、`yuuko`（LaunchAgent，状态目录 `~/.cf-probe`）
- 通过 `nixos.vps` 自动启用：`vps-cc`、`vps-oc-amd`、`vps-oc-arm`（systemd `DynamicUser`，状态目录 `/var/lib/cf-probe`）
- 单机导入：`hk1box`（[hosts/hk1box/default.nix](../../../../hosts/hk1box/default.nix)）
- 非本仓主机：`pve` 不受 `nix-config` 管理，直接在目标机执行 `cf-edge` 中 `just cfsm-bootstrap` 输出的单行 `install.sh` 命令（`-auto_update=0`）安装为 systemd 服务 `cf-probe`

## 运行机制

- 二进制由 `_package.nix` 锁定上游 release 哈希安装，wrapper 强制写入 `AUTO_UPDATE="0"` 避免覆盖只读 Nix store
- 上报地址由 `secretVars.mainDomain` 在求值期拼接为 `https://nodes.<mainDomain>/update`
- 启动前以幂等方式将 sops 解密得到的 `SERVER_ID`、`SECRET` 与上报地址合并进可写 `config.conf`，保留服务端动态下发的采集间隔、Ping 节点与 UA 等字段

## 密钥约定（`secrets.nix`）

共享密文 `sops/secrets/cfsm.yaml` 加密给上述 6 台主机与管理机的 age 公钥：

```yaml
cfsm:
  api_secret: <API_SECRET>
  servers:
    vps-cc: <uuid>
    vps-oc-amd: <uuid>
    vps-oc-arm: <uuid>
    sakamoto: <uuid>
    yuuko: <uuid>
    hk1box: <uuid>
```

各节点 UUID 可由 `cf-edge` 仓库的 `just cfsm-bootstrap` 幂等生成
