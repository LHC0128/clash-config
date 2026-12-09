# 可选备用入口：WireGuard（手机 / iPad 系统原生客户端）

> 当 OneXray / v2rayNG 装不上、配置丢失或客户端升级异常时，可用系统原生 WireGuard App 直接连 VPS。
> 出口与现有移动端**完全一致**：接入 VPS 上同一个 Xray `hy2-bridge` 分流入口（`127.0.0.1:10080`），复用当前的 `split`（默认：Claude/AI → 住宅，其余 → VPS 直出）或 `full`（全量住宅）策略。

## 1. 架构

```
手机 / iPad（系统 WireGuard App，AllowedIPs = 0.0.0.0/0, ::/0）
   │  WireGuard / UDP 51820（NoiseIK，PSK，MTU 1280）
   ▼
VPS 203.0.113.10
   └─ sing-box 1.14+（独立实例 sing-box-wg，仅监听 51820/udp）
        ├─ DNS 53 → hijack-dns → TCP 8.8.8.8（经 Xray）
        ├─ 其余 UDP / ICMP / IPv6 → reject（fail-closed）
        └─ TCP → SOCKS5 127.0.0.1:10080（Xray hy2-bridge 入站，带嗅探）
              └─ 复用 Xray 现有 routing（split：Claude/AI → 住宅 198.51.100.20，其余 → VPS 直出）
```

- WireGuard 由 **sing-box 用户态**实现（`type: wireguard` endpoint），不用内核模块、不开 `ip_forward`、不改 iptables，也不碰 Xray / `sing-box-hy2` 的配置。
- 独立 systemd 单元 `sing-box-wg.service`（模板见 [templates/sing-box-wg.service](../templates/sing-box-wg.service)），停用它只影响 WireGuard，不影响 443 / 8443。
- 与 Hysteria2 共用 Xray 的 `hy2-bridge` loopback 入站（`127.0.0.1:10080`）：只要已部署默认模板（未禁用 `hy2`），Xray 侧无需任何改动。

## 2. 模板文件

| 文件 | 用途 |
|---|---|
| [templates/sing-box.wg.json.tpl](../templates/sing-box.wg.json.tpl) | 服务端 `/etc/sing-box/wg.json` 脱敏模板 |
| [templates/sing-box-wg.service](../templates/sing-box-wg.service) | 服务端 systemd 单元模板 |
| [templates/wireguard-client.conf.example](../templates/wireguard-client.conf.example) | 手机/iPad 客户端导入配置模板 |

> 本文所有 `203.0.113.10` / `198.51.100.20` 与 `REPLACE_*` 均为示例占位符，部署前必须替换成你自己的 VPS 公网 IP 与现场生成的密钥。

## 3. VPS 端部署（手动旁路，只增不改）

前置要求：VPS 已按 [docs/vps.md](vps.md) 部署好 Xray（含 `hy2-bridge` `127.0.0.1:10080`），且已安装 `sing-box`（1.14+）。

1. **生成服务端与客户端密钥对及 PSK**：

```bash
sing-box generate wg-keypair   # 记录服务端 PrivateKey 与 PublicKey
sing-box generate wg-keypair   # 记录客户端 PrivateKey 与 PublicKey
openssl rand -base64 32        # 记录预共享密钥 PSK
```

2. **填写服务端配置**：基于 [templates/sing-box.wg.json.tpl](../templates/sing-box.wg.json.tpl) 替换 `REPLACE_SERVER_PRIVATE_KEY`、`REPLACE_CLIENT_PUBLIC_KEY`、`REPLACE_PRESHARED_KEY`，保存到 `/tmp/wg.json` 后校验并安装：

```bash
sing-box check -c /tmp/wg.json
install -d -m 755 /etc/sing-box
install -m 600 -o root -g root /tmp/wg.json /etc/sing-box/wg.json
rm -f /tmp/wg.json
```

3. **安装 systemd 单元并放行 UDP 51820**：

```bash
# 将 templates/sing-box-wg.service 复制到 /etc/systemd/system/sing-box-wg.service
systemctl daemon-reload
systemctl enable --now sing-box-wg
if command -v ufw >/dev/null 2>&1; then ufw allow 51820/udp; fi
```

## 4. 手机 / iPad 导入

基于 [templates/wireguard-client.conf.example](../templates/wireguard-client.conf.example) 填入客户端私钥、服务端公钥、PSK 与你的 VPS IP，保存为本地文件（如 `phone.conf`，切勿提交仓库），或用任意本地二维码工具转成二维码：

- **iPhone / iPad**：App Store 安装官方 **WireGuard** → `+` → 扫描二维码或从文件导入 → 建议在系统「设置 → VPN」开启按需连接 / Always On。
- **Android**：安装官方 **WireGuard**（`com.wireguard.android`）→ `+` → 扫描二维码或从文件导入 → 系统「设置 → VPN → WireGuard ⚙」开启 **始终开启的 VPN** + **阻止未通过 VPN 的连接**（系统级 kill switch）。

## 5. 验证

| # | 操作 | 期望（`split` 默认模式） |
|---|---|---|
| 1 | 打开 `https://api.ipify.org` | 你的 VPS 公网 IP |
| 2 | 打开 `https://ipleak.net/` | 你的住宅出口 IP |
| 3 | 打开 `https://ipv6.icanhazip.com` | 打不开 / 无结果（隧道内 IPv6 已 reject，不泄漏） |
| 4 | 检查服务端监听与日志 | `ss -lunp \| grep 51820`、`journalctl -u sing-box-wg -n 30` |

## 6. 加设备 / 切换全量住宅 / 回滚

- **加第二台设备**：再生成一对密钥与 PSK，在 `/etc/sing-box/wg.json` 的 `peers` 追加 `allowed_ips: ["10.77.0.3/32"]`，客户端 `Address` 改 `10.77.0.3/32` 并重启 `sing-box-wg`。
- **可选切成全量住宅**（仅在确实需要所有网站都走住宅时）：把 `/etc/sing-box/wg.json` 的 `server_port` 从 `10080` 改成 `1080`（Xray `socks-local` 入站）并重启；代价是住宅流量/带宽全量消耗且非 DNS UDP / IPv6 仍不可用。
- **回滚**：

```bash
systemctl disable --now sing-box-wg
rm -f /etc/systemd/system/sing-box-wg.service /etc/sing-box/wg.json
systemctl daemon-reload
ufw delete allow 51820/udp 2>/dev/null || true
```

## 7. 已知限制与安全提醒

- **UDP 51820 无伪装**：部分校园网或蜂窝运营商可能丢弃 WireGuard UDP；遇到丢包/握手失败时优先用 Hysteria2（见 [docs/hysteria2.md](hysteria2.md)）。
- **不支持非 DNS UDP 与 IPv6**：为保证 fail-closed，隧道内除 DNS 53 外的 UDP 与所有 IPv6 一律 reject。
- **客户端配置等同密码**：`phone.conf` / `wg-*.conf` / 二维码均含私钥与 PSK，已在 `.gitignore` 忽略，切勿提交、发群或截图公开；设备丢失时从 `peers` 删掉对应公钥并重启即可吊销。
