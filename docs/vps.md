# 部署 VPS（Xray / VLESS+REALITY）

> 目标：让 VPS 监听 443（VLESS+REALITY）和 127.0.0.1:1080（`socks-local`，供 SSH 隧道/专用浏览器单出口走住宅），
> 默认 `routing.mode=split` 把 Claude/AI/Google 域名与 `socks-local` 转发到你的住宅代理、YouTube 与其余直出；
> 可选 `routing.mode=full` 把所有出站都转给住宅代理。
> 所有命令里的 HOST 都换成你的 VPS；不要把真实 IP 提交回仓库。

## 最快路径（脚本版，推荐）

Windows 上先准备好 `ssh clash-vps` 免密（[../scripts/Add-SshKey.ps1](../scripts/Add-SshKey.ps1)），然后：

~~~powershell
# 1) 在 VPS 上生成 UUID/REALITY 参数、测住宅出口，并写好 config.local.json
.\scripts\Init-Config.ps1 -VpsHost HOST -ResHost RES_HOST -ResPort RES_PORT -ResUser RES_USER -ResPass '<PASS>' -InstallXray

# 2) 生成 build/vps/config.json + build/vps/sing-box.json（HY2 默认开）
.\scripts\Render-All.ps1

# 3) 部署（备份 → xray run -test → 替换 → 重启 → 校验 → chattr +i；HY2 证书自动签发）
scp .\build\vps\config.json clash-vps:/tmp/xray-config.json
scp .\build\vps\sing-box.json clash-vps:/tmp/sing-box.json
scp .\vps\deploy.sh clash-vps:/tmp/clash-deploy.sh
ssh clash-vps "bash /tmp/clash-deploy.sh /tmp/xray-config.json /tmp/sing-box.json <证书域名>"
~~~

`deploy.sh` 测试/启动失败会自动回滚，成功后打印 `ss -lntp` 里的 443 / 1080。
脚本不碰 SSH 和防火墙：**443 要在服务商面板 / ufw 里放行**（见第 5 步）。

Hysteria2 部分（第二个参数）会额外：用 certbot 签发 `<证书域名>` 的证书（80/tcp 做 HTTP-01）、校验并安装
`build/vps/sing-box.json`、创建 `sing-box-hy2.service`、装证书续期 hook、启动并校验 UDP 监听。
不要 HY2 就只传第一个参数（部署前把 `hy2.enabled` 改成 `false` 再 Render）。

下面是手动等价操作：脚本报错时照着做。

## 0. 前提

- VPS 是 Ubuntu/Debian，root 可 SSH；
- 已安装 Xray（没有就按第 1 步）；
- 你有住宅代理的协议/host/port/账密/出口 IP；
- Windows 上已生成 build/vps/config.json（scripts/Render-All.ps1）。

## 1. 安装 Xray

在 VPS 上：

~~~bash
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
xray version
~~~

官方脚本会创建 xray 用户、systemd 单元和 geo 数据目录。

## 2. 生成参数

在 VPS 上：

~~~bash
xray uuid
xray x25519
openssl rand -hex 8
~~~

- xray uuid → vps.uuid
- xray x25519 的 Private key → vps.realityPrivateKey
- xray x25519 的 Public key → vps.realityPublicKey
- openssl rand -hex 8 → vps.realityShortId
- vps.sni 选一个真实、可 TLS 访问、支持 TLS 1.3 的站点（默认 `www.microsoft.com`），不要用被墙的域名

手动方式：把结果填进 Windows 的 config.local.json，然后：

~~~powershell
.\scripts\Test-Config.ps1
.\scripts\Render-All.ps1
~~~

## 3. 上传配置

在 Windows 项目根目录：

~~~powershell
scp .\build\vps\config.json root@HOST:/tmp/xray-config.json
~~~

如果 SSH 端口不是 22：

~~~powershell
scp -P 2222 .\build\vps\config.json root@HOST:/tmp/xray-config.json
~~~

如果已经用 [../scripts/Add-SshKey.ps1](../scripts/Add-SshKey.ps1) 配好别名，把 `root@HOST` 换成 `clash-vps`，端口也不用再写 `-P`。

## 4. 测试并替换（在 VPS 上）

~~~bash
C=/usr/local/etc/xray/config.json
cp -a "$C" "/root/xray-backup-$(date +%Y%m%d-%H%M%S).json"

chown root:xray /tmp/xray-config.json
chmod 640 /tmp/xray-config.json
XRAY_LOCATION_ASSET=/usr/local/share/xray xray run -test -config /tmp/xray-config.json
~~~

必须看到 Configuration OK。然后：

~~~bash
chattr -i "$C" 2>/dev/null || true
systemctl stop xray
mv /tmp/xray-config.json "$C"
chown root:xray "$C"
chmod 640 "$C"
systemctl start xray
sleep 2
systemctl is-active xray
chattr +i "$C"
~~~

chattr +i 是只读锁；以后改配置要先 chattr -i。

以上第 3–4 步等价于 `vps/deploy.sh`（多了自动回滚和启动校验）：

~~~powershell
scp .\vps\deploy.sh clash-vps:/tmp/clash-deploy.sh
ssh clash-vps "bash /tmp/clash-deploy.sh /tmp/xray-config.json"
~~~

## 5. 防火墙

~~~bash
ufw allow 22/tcp
ufw allow 443/tcp
ufw allow 8443/tcp   # 只有启用访客入口时需要
ufw allow 80/tcp     # 只给 Let's Encrypt 证书签发/续期用（HTTP-01）
ufw allow 443/udp    # Hysteria2（默认开）
ufw allow 8443/udp   # Hysteria2 备用端口（默认开）
ufw status
~~~

云厂商的安全组也要放行同样端口。

## 6. 确认监听

~~~bash
ss -lntp | grep -E ':443|:1080|:8443'
~~~

应看到：

- *:443（Xray，VLESS+REALITY）
- 127.0.0.1:1080（Xray socks，只给本机/SSH 隧道）
- 127.0.0.1:10080（Xray `hy2-bridge`，只给 sing-box 旁路，外部不可达）
- *:8443（可选访客）

Hysteria2 是 UDP，用 `ss -ulnp | grep -E ':(443|8443) '` 查看（默认由 sing-box 监听 UDP 443 / 8443）。

> 443 入站的 clients 默认有两个 UUID：电脑的 `vps.uuid` 和 iPad / 手机的 `ipad.uuid`（`email: ipad`）。
> `Render-All.ps1` 生成的 `build/client/ipad-qr.png` 是 iPad 那个独立 UUID 的二维码，部署完成后给手机 / iPad 的 OneXray 扫码；
> 步骤见 [onexray.md](onexray.md)。不想开这个入口就把 `ipad.enabled` 改成 `false` 后重新 Render + 部署。
>
> **Hysteria2**（默认开）：客户端用 `build/client/hy2-link.txt` / `hy2-qr.png`，详见 [hysteria2.md](hysteria2.md)；
> 证书域名在 `build/summary.txt` 里（`<VPS_IP>.sslip.io`，也可在 `hy2.certDomain` 自定义）。

## 7. 验证住宅出口

在 VPS 上：

~~~bash
curl -sS --socks5-hostname 127.0.0.1:1080 https://claude.ai/cdn-cgi/trace
~~~

应返回你的住宅出口 IP（residential.expectedExitIp）。如果不是：

- 住宅账密/白名单不对；
- 住宅 host/port 不对；
- VPS 的 IP 没加进住宅白名单；
- Xray 路由没命中 Claude 域名（split 模式；看 journalctl -u xray -n 100）。

再验证非 Claude：

~~~bash
curl -sS --socks5-hostname 127.0.0.1:1080 https://api.ipify.org
~~~

应返回**住宅出口 IP**（`socks-local` 供专用浏览器隧道使用，在 `split` 和 `full` 模式下均强制单出口走住宅，防止 Cloudflare beacon 等第三方请求泄露机房 IP）。
若想验证 443 主入口在 `split` 模式下的分流效果（Claude 走住宅、普通流量走 VPS IP），装好客户端后用 `verify-new-machine.ps1` 验证。

## 8. 从 Windows 预验证（客户端装之前）

先建一个临时隧道：

~~~powershell
ssh -N -L 1081:127.0.0.1:1080 root@HOST
~~~

另开一个 PowerShell：

~~~powershell
curl.exe -sS --proxy socks5h://127.0.0.1:1081 https://claude.ai/cdn-cgi/trace
curl.exe -sS --proxy socks5h://127.0.0.1:1081 https://api.ipify.org
~~~

两条都应返回住宅 IP（`socks-local` 隧道强制单出口走住宅）。通过后再装客户端。

## 9. 访客入口（可选）

- config.local.json 里 vps.guest.enabled=true，填 port/uuid；
- 重新 Render，按第 3–4 步替换配置；
- 给朋友的链接/二维码不要提交到仓库；
- 访客走 direct（VPS IP），不接触住宅 —— 全量模式也保持这一条例外（不给别人烧你的住宅流量）；
- 不想给访客就 enabled=false，Render-All 会删除 8443 入站和对应路由。

## 10. 回滚

~~~bash
C=/usr/local/etc/xray/config.json
chattr -i "$C"
cp -a /root/xray-backup-YYYYMMDD-HHMMSS.json "$C"
chown root:xray "$C"
chmod 640 "$C"
systemctl restart xray
chattr +i "$C"
~~~

## 安全提醒

- 私钥、UUID、住宅账密只存在于 config.local.json 和 VPS 的 config.json，不进 git。
- 不要把 /root/xray-backup-*.json 下载到公共电脑。
- 不要开放 1080 到公网；它只应该监听 127.0.0.1。
- 不要给 443 配 fallback 到 direct；Claude 必须 fail-closed。
