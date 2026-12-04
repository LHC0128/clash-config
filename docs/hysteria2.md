# 可选入口：Hysteria2（QUIC/UDP）——默认已生成

> 本模板**默认同时生成两个入口**：Xray（VLESS+REALITY / TCP 443）和 Hysteria2（QUIC / UDP 443 + UDP 8443）。
> 客户端用 `ENTRY` 组在两者之间手动切换；不想要就 `hy2.enabled=false`（或 `Init-Config -NoHy2`）。
> 两个入口最终都走**同一套 Xray 路由**：默认 `split`（Claude/AI → 住宅，其余 → VPS 直出）；可选 `full` 全量住宅。两种模式下两个入口的出口都一致。

## 1. 为什么需要它

移动网络/国际链路在高峰期经常是高延迟 + 丢包，TCP + REALITY 对丢包很敏感（页面很慢或打不开）。
Hysteria2 基于 QUIC/UDP，自带拥塞控制和抗丢包能力，在这种网络下通常明显好于 TCP。
它是一个**可选入口**，不是必需品：Wi-Fi / 家宽下继续用 VLESS+REALITY 即可。

## 2. 架构

~~~
Clash / OneXray
  ├─ VLESS + REALITY / TCP 443 ─────────────────────┐
  └─ Hysteria2 / UDP 443（备 8443）──► sing-box 旁路 ──┤
                                       SOCKS 127.0.0.1:10080
                                                      ▼
                                     Xray `hy2-bridge` 入站（仅本机，带嗅探）
                                                      ▼
                                     与 TCP 入口相同的 routing
                                     split（默认）Claude/AI → 住宅 198.51.100.20，其余 → VPS 直出；
                                     full（可选）全部 → 住宅；UDP → 拦截
~~~

- Xray 侧只多一个 **loopback 入站 `hy2-bridge`**（`127.0.0.1:10080`，外部不可达；TLS/HTTP 嗅探把 IP 目标还原成域名）。
- sing-box 侧只做 Hysteria2 接入，然后交给 Xray；**分流规则不重复维护**。
- 证书用 **Let's Encrypt**（HTTP-01，需要 80/tcp 可达）。默认用 `sslip.io` 把 VPS IP 变成域名，**不用自己买域名**：
  `203.0.113.10` → `203-0-113-10.sslip.io`（`Render-All.ps1` 自动推导）。

## 3. 默认值与开关

| 项 | 默认 | 怎么改 |
|---|---|---|
| 是否启用 | **开** | `config.local.json` → `hy2.enabled=false`；或 `Init-Config -NoHy2` |
| 端口 | UDP `443`（主）+ UDP `8443`（备） | `hy2.port` / `hy2.altPort` |
| 密码 | 随机生成（18 字节 base64url） | `hy2.password`（至少 12 位） |
| 证书域名 | `<VPS_IP>.sslip.io` | `hy2.certDomain`（用自己的域名时填） |
| 证书 | Let's Encrypt，部署时自动签发 | certbot timer 自动续期；deploy hook 自动重启服务 |
| 客户端节点名 | `<节点名>-HY2` / `<节点名>-HY2-8443` | 由 `client.nodeName` 派生 |

## 4. 部署（默认流程里已经包含）

~~~powershell
# 1) 生成 build/（默认就带 HY2：build/vps/sing-box.json + build/client/hy2-link.txt + hy2-qr.png）
.\scripts\Render-All.ps1

# 2) 上传（Xray 配置 + sing-box 配置 + 部署脚本）
scp .\build\vps\config.json clash-vps:/tmp/xray-config.json
scp .\build\vps\sing-box.json clash-vps:/tmp/sing-box.json
scp .\vps\deploy.sh clash-vps:/tmp/clash-deploy.sh

# 3) 部署（第 3 个参数是证书域名；deploy 会校验 sing-box 配置、签发证书、装服务、开防火墙）
ssh clash-vps "bash /tmp/clash-deploy.sh /tmp/xray-config.json /tmp/sing-box.json <证书域名>"
~~~

`vps/deploy.sh` 在 HY2 部分会做：

1. 缺证书时 `certbot certonly --standalone --http-01-port 80 -d <证书域名>`（需要 80/tcp 可达）；
2. `sing-box check` 校验生成的配置，失败则不动线上；
3. 安装 `/etc/sing-box/hy2.json`（600）+ `sing-box-hy2.service`，装证书续期 hook，启动并校验 UDP 监听；
4. 放行 `80/tcp`、`443/udp`、`8443/udp`（有 ufw 时）。

> 手动操作等价步骤见本文第 8 节和 [vps.md](vps.md)；不想要 HY2 时部署只传 Xray 配置那一个参数即可。
> 模板源文件：`templates/sing-box.hy2.json.tpl`（服务端）与 `templates/sing-box-hy2.service`（systemd），一般不用手改。

## 5. 客户端

### Clash Verge / mihomo（Windows，默认配置自带）

- `Render-All.ps1` 生成的 profile 里有 `ENTRY` 组，成员：
  `VPS`（TCP）/ `VPS-HY2`（UDP 443）/ `VPS-HY2-8443`（备用）；
- `Claude` / `AI` / `PROXY` 都跟随 `ENTRY`：**换入口时全部流量一起换**，规则不用动；
- 用法：Verge → 代理 → `ENTRY` → 选择入口；默认选中 `VPS`（TCP），行为与以前一致。

### OneXray（iPad / 手机）

- `build/client/hy2-link.txt`：两条 `hysteria2://` 链接（UDP 443 / UDP 8443），`hy2-qr.png` 是 443 那条的二维码；
- Servers → Add servers → **Paste link** 导入；与 `ipad-link.txt` 的 TCP 节点并存，Connect 页切换；
- **OneXray 强制校验证书**（不接受 `insecure` 链接），所以服务端必须用可信证书——本模板默认就是 Let's Encrypt。

## 6. 验证

| 位置 | 命令 / 操作 | 期望 |
|---|---|---|
| VPS | `systemctl status sing-box-hy2` | active |
| VPS | `journalctl -u sing-box-hy2 -f` | 能看到 `inbound connection ...` 与 `outbound/socks` |
| VPS | `ss -ulnp \| grep -E ':(443\|8443) '` | sing-box 监听 UDP 443/8443 |
| VPS | `certbot certificates` | 有 `hy2.certDomain` 的证书，未过期 |
| 客户端 | 打开 <https://ipleak.net/> | IP = 住宅出口（`residential.expectedExitIp`） |
| 客户端 | 打开 <https://api.ipify.org> | IP = VPS 公网 IP |
| 客户端 | `https://api.anthropic.com/v1/messages` | 405（可达） |

## 7. 回滚

~~~bash
# 只停 HY2，不影响 Xray / TCP 入口
systemctl disable --now sing-box-hy2
ufw delete allow 443/udp 2>/dev/null || true
ufw delete allow 8443/udp 2>/dev/null || true
~~~

也可以在 `config.local.json` 里 `hy2.enabled=false` 后重新 Render（客户端不再有 HY2 节点），
但**已部署的 sing-box-hy2 需要手动停**（deploy 不传 sing-box 参数时不会动它）。

## 8. 手动部署（不用 deploy.sh 时）

~~~bash
# 前置：装 certbot + sing-box；放行 80/tcp、443/udp、8443/udp
apt-get update && apt-get install -y certbot
curl -fsSL https://sing-box.app/install.sh | sh
systemctl disable --now sing-box 2>/dev/null || true   # 官方包自带的默认服务，本项目不用它

# 证书（域名必须解析到本机）
certbot certonly --standalone --http-01-port 80 -d <证书域名> --register-unsafely-without-email --agree-tos -n

# 部署 sing-box 配置（路径以 build/vps/sing-box.json 为准）
sing-box check -c /tmp/sing-box.json
install -m 600 /tmp/sing-box.json /etc/sing-box/hy2.json
# 再按 vps/deploy.sh 里的 unit 内容创建 sing-box-hy2.service，然后 enable/restart
~~~

## 9. 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| 部署时 certbot 失败 | 域名没有解析到这台 VPS；80/tcp 被占用或被挡（安全组/ufw）；sslip 域名只对公网 IP 有效 |
| 客户端导入不了 | OneXray 不接受 `insecure` 链接：确认链接里没有 `insecure=1`、`sni` 与证书域名一致 |
| 连上但没流量 | 端口错（443/8443）、证书域名不匹配、VPS 安全组没放 UDP |
| UDP 443 连不上 | 部分运营商拦 UDP 443，换 8443 那条链接 |
| 切换后首次请求失败 | QUIC 首连建立较慢，重试一次即可 |
| 想用自己的域名 | `hy2.certDomain` 填域名（A 记录指向 VPS）→ 重新 Render + 部署 |
| 怀疑证书没续期 | `certbot renew --dry-run`；hook 在 `/etc/letsencrypt/renewal-hooks/deploy/sing-box-hy2.sh` |

## 10. 安全提醒

- Hysteria2 密码就是这个入口的凭据：**不要提交、不要发群、不要放公开网盘**；
- 换密码：改 `config.local.json` 的 `hy2.password` → 重新 Render → 重新部署 → 客户端重新导入链接；
- 入口只提供加密与可达性，**Claude 的出口仍由 Xray 的 residential 规则决定**，HY2 不会让 Claude 走别的出口；
- 不要把 `build/client/*.txt`、`*.png` 这类含凭据的文件提交进仓库（`build/` 已 gitignore）。
