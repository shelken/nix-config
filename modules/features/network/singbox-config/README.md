# singbox-config

## 生成订阅 URL

```bash
singbox-config mac                   # 写进剪切板，粘到 SFM
singbox-config router --push hk1box  # 推到主机并立即拉取
```

平台（`mac` / `ios` / `router`）与共用节点列表集中在 `default.nix` 定义，对照 proxy 仓库的 `config/sing-box/platforms/`。其中 `1024proxy` 仅需在 1Password `Projects/proxy/1024proxy` 填一条 `proxy1024://<用户名>:<密码>`，服务端按底模 `proxy1024` 配方自动展开各地区节点。改配置后先 `just hm` 让已安装生成器指向新模板再执行。`--push` 经 SSH 把 URL 写入主机的 `/var/lib/sing-box-sub/url`（0600），再启动 `sing-box-sub-update` 并打印其日志。仅模板、节点或 `clash-secret` 变化时需要重新生成

## 路由端 overlay 与约定

- `dns.servers` 的 `dns-lan`：填主路由地址。底模路由角色不含 `fragments/base/dns-lan-resolver.json`（`type: local` 仅对 `*.local` 走内置 mDNS），底模五处 DNS 规则与 `route.default_domain_resolver` 都依赖此 tag，缺失会导致配置无法启动
- `clash_api.external_controller`：路由底模已监听 `0.0.0.0:9090`，overlay 再显式声明以便与 `secret` 集中管理
- `int.<域名>` 不再配固定应答：已登记在 proxy 仓库 `MyDirect.yaml`，经 `MyDirect-dns → dns-lan` 由主路由 dnsmasq 应答；前提失效时按 proxy 仓库 ADR-0014 把 `fragments/base/dns-deployment.json` 加回 `roles.router`
- 哪些设备走旁路由由主路由 DHCP tag（或客户端手动指网关）决定；到达 `hk1box` 的局域网流量除本机自身与放行解析器（`223.5.5.5:53`）外，统一由 sing-box 接管
- `dns.rules` 的 `tun-in` 规则：供需要真实公网 IP 的客户端（如 `sakamoto` 的镜像缓存，避免触发 distribution 3.1.4+ 拒绝 `198.18.0.0/15` 重定向的 SSRF 防护）显式指定 `198.51.100.2` 复用 `dns-proxy` 解析，未显式指定的查询继续经 `dns-in` 走原有 FakeIP 链路
