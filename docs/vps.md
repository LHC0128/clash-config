# 部署 VPS（Xray / VLESS+REALITY）

> 目标：让 VPS 监听 443（VLESS+REALITY）和 127.0.0.1:1080（socks 供 SSH 隧道/本机测试），
> 并把 Claude/AI 域名转发到你的住宅代理，其余直出。
> 所有命令里的 HOST 都换成你的 VPS；不要把真实 IP 提交回仓库。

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
- vps.sni 选一个真实、可 TLS 访问的站点（例如 www.example.com），不要用被墙的域名

把结果填进 Windows 的 config.local.json，然后：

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

## 5. 防火墙

~~~bash
ufw allow 22/tcp
ufw allow 443/tcp
ufw allow 8443/tcp   # 只有启用访客入口时需要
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
- *:8443（可选访客）

## 7. 验证住宅出口

在 VPS 上：

~~~bash
curl -sS --socks5-hostname 127.0.0.1:1080 https://claude.ai/cdn-cgi/trace
~~~

应返回你的住宅出口 IP（residential.expectedExitIp）。如果不是：

- 住宅账密/白名单不对；
- 住宅 host/port 不对；
- VPS 的 IP 没加进住宅白名单；
- Xray 路由没命中 Claude 域名（看 journalctl -u xray -n 100）。

再验证非 Claude：

~~~bash
curl -sS --socks5-hostname 127.0.0.1:1080 https://api.ipify.org
~~~

应返回 VPS 的公网 IP。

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

第一条是住宅 IP，第二条是 VPS IP。通过后再装客户端。

## 9. 访客入口（可选）

- config.local.json 里 vps.guest.enabled=true，填 port/uuid；
- 重新 Render，按第 3–4 步替换配置；
- 给朋友的链接/二维码不要提交到仓库；
- 访客走 direct（VPS IP），不接触住宅；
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
