# AGENTS.md — 给安装 agent 的作业单

> 你的任务：在这台 Windows 上，根据用户**自己的** VPS 和**静态住宅 IP**，生成并安装一套
> Clash + Claude 分流（可选服务器端全量住宅 IP）+ 断线保护 + 专用浏览器。
>
> **绝对不要复用示例值。** 203.0.113.x、198.51.100.x、00000000-... 都是文档占位符。
>
> **核心原则：只问 8 个值，其余全部默认。** 不要像旧版那样把 UUID、SNI、端口、浏览器、
> 目标站点、时区、访客入口逐条问一遍 —— 这些都有默认值，脚本会自己生成或探测。

---

## 0. 开工前（一次说完）

### 0.1 保护说明

先读 [docs/protection.md](docs/protection.md)。开始前用一段话告诉用户：

- Claude 会被防火墙限制为只能走 TUN，代理挂了 Claude 会断网，这是预期；
- 专用浏览器发现泄漏会被关掉，不是 bug；
- 其它程序没有全机 kill-switch，Verge 退出后可能直连。

### 0.2 用户还没买 VPS / 静态住宅 IP

直接把链接发过去，不要先问参数（都是**我的邀请码**，见 [docs/buy.md](docs/buy.md)）：

| 买什么 | 链接 | 邀请码 |
|---|---|---|
| VPS | <https://my.racknerd.com/aff.php?aff=22764> | `aff=22764` |
| 静态住宅 IP | <https://share.cliproxy.com/share/5qkahbobx> | `5qkahbobx` |

建议配置：RackNerd KVM 1C1G / 20G+ / 美西 / **Ubuntu 24.04**；住宅 IP 选**静态 SOCKS5**，城市与 Claude 账号一致。
买完让用户把「VPS：IP / 端口 / 用户名 / 密码」和「静态 IP：host / port / 用户名 / 密码」发过来即可。

---

## 1. 只问这 8 个值（一条消息问完，不要一条一条问）

把下面这段整段发给用户：

~~~text
我只需要 8 个值（其中 3 个有默认值），其余全部用默认：

1. VPS 公网 IP：
2. SSH 端口（默认 22，直接回车）：
3. SSH 用户名（默认 root，直接回车）：
4. SSH 密码，二选一：
   A. 给我密码 —— 我只用它登录一次装公钥，之后只用密钥，密码不写进任何文件、不进日志
   B. 不给密码 —— 我生成密钥后给你一条命令，你粘到 VPS 服务商面板的「网页终端 / VNC」里执行一次
5. 静态住宅 IP 的 host（面板里的 Proxy Host / Gateway）：
6. 端口：
7. 用户名（IP 白名单模式留空）：
8. 密码：

默认会这么做，不同意再改（不用逐项确认）：
443 入口、官方脚本装 Xray、随机 UUID/REALITY、SNI www.microsoft.com、访客入口关闭、
Claude/ChatGPT/Gemini/Google 及专用浏览器走住宅（其余 VPS 直出、国内直连；可选全量住宅）、浏览器 SSH 隧道模式（Add-SshKey 已配好别名）、时区跟住宅 IP 城市走。

另外需要在你 VPS 上替换一次 xray 配置并重启 xray 服务（不动 SSH、防火墙和其它服务），可以吗？
~~~

这一条消息之后，最多再问**一次**「能不能在你 VPS 上装 Xray / 重启 xray」。答案「可以」就一路做完。

### 1.1 不要再问的东西（全部有默认值）

| 项 | 默认值 | 用户要改才问 |
|---|---|---|
| Xray 入口端口 | 443 | 改 config.local.json 的 `vps.port` |
| UUID / REALITY 公私钥 / shortId | 在 VPS 上用 `xray` 生成 | 不用问 |
| SNI | `www.microsoft.com` | `-Sni` |
| 访客入口 8443 | 关闭 | `-Guest` |
| iPad / 手机（OneXray） | 默认开：443 加独立 UUID（`email: ipad`），生成 `ipad-link.txt` + `ipad-qr.png` | `-NoIpad` |
| Hysteria2（QUIC/UDP） | 默认开：UDP 443（备 8443），随机密码，Let's Encrypt 证书（`<VPS_IP>.sslip.io` 自动推导）；生成 `sing-box.json` + `hy2-link.txt` + `hy2-qr.png` | `-NoHy2` |
| 住宅协议 | socks5 | `-ResProtocol http` |
| 住宅出口 IP / 城市 | 从 VPS 经住宅代理探测 | `-ExpectedExitIp` / 改 config |
| 路由模式 | `split`：分流（Claude/AI/Google 及专用浏览器隧道 → 住宅，国内直连，其余 VPS 直出） | `routing.mode=full` 切全量住宅 |
| 浏览器 | SSH 隧道模式；自动选 ego lite → Chrome；默认打开 claude403 检测页 | 改 config 的 `browser.mode`（clash 回退）/`browser.targetUrl` |
| 时区 / 语言 | 跟住宅 IP 城市走 | 改 config 的 `browser.timezone/locale` |
| Clash 端口 / 节点名 / 组名 / profile | 7897 / 9097 / VPS / ENTRY,PROXY,Claude,AI / localconfig | 改 config |
| SSH 别名 / 密钥路径 | `clash-vps` / `~/.ssh/id_ed25519_clash` | 不用问 |

### 1.2 用户答不上来时

- 不知道静态 IP 的 host / port：让用户打开面板复制 Proxy Host / Port 那一行，**不要猜**。
- 没有静态住宅 IP：这套东西装不了（Claude 会从 VPS 的机房 IP 出去，等于白装），先买；不要拿机房代理冒充。
- 不要为了「多确认一遍」重复问已经给过的值。默认值直接生效，最后汇报里说明即可。
- 用户只要 Clash、不要浏览器：最后加 `-SkipBrowser`。

---

## 2. 准备 SSH（二选一，都在 Windows 上）

先确认有 OpenSSH 客户端：

~~~powershell
if (-not (Get-Command ssh.exe -ErrorAction SilentlyContinue)) {
    Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0
}
~~~

### A. 用户给了密码 —— agent 自动装公钥（推荐）

~~~powershell
.\scripts\Add-SshKey.ps1 -VpsHost <IP> -SshUser root -SshPort 22 -SshPassword '<密码>'
~~~

脚本做的事：

1. 生成 `%USERPROFILE%\.ssh\id_ed25519_clash`（已有就复用），写 `~/.ssh/config` 的 `Host clash-vps`；
2. 用 **Posh-SSH**（首次会自动装模块，非交互）把公钥追加到 VPS 的 `~/.ssh/authorized_keys`；
   Posh-SSH 不可用时**弹一个控制台窗口**，让用户在窗口里输一次密码；
3. 用密钥验证 `ssh clash-vps`，退出码 0 才算成功。

要求：

- 密码只出现在这一条命令里：不要 echo、不要写进 config.local.json、不要贴进日志或提交；
- 先得到用户同意（流程是「登录一次装公钥」，不是改密码）；
- 不要在 VPS 上关闭密码登录或改 sshd 配置。

### B. 用户不给密码 —— 让用户粘一条命令

~~~powershell
.\scripts\Add-SshKey.ps1 -VpsHost <IP> -SshUser root -SshPort 22
~~~

脚本会打印三条命令（A：VPS 面板网页终端，最简单；B：另一台能登录的电脑；C：本机交互输密码）。把 **A** 那条原样发给用户，并说明：

1. 打开 VPS 服务商面板 → Console / VNC / 网页终端；
2. 用 root 登录后粘贴、回车（没有报错就是成功）；
3. 回来说一声「好了」。

然后**重跑同一条命令**（不带 -SshPassword）验证；退出码 0 才能进入下一步。
不要把用户密码要过来，也不要把公钥塞进聊天之外的文件。

### 2.1 `ssh clash-vps` 还是不通

| 现象 | 处理 |
|---|---|
| `Permission denied (publickey)` | 公钥没写进去 / 用户名不对：重跑 B 里的命令，确认 `~/.ssh/authorized_keys` 有这一行 |
| `Connection timed out` | 22 端口没放行：让用户在服务商面板 / 云防火墙放行 |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | 重装过系统：`ssh-keygen -R <IP>` 后重试 |
| 密码对但 SSH 拒绝 | 服务商禁用 root 密码登录：走 B 路径（面板网页终端） |
| Posh-SSH 装不上 | 网络受限：忽略提示，走窗口输密码，或直接走 B 路径 |

---

## 3. 生成 config.local.json（一条命令）

~~~powershell
.\scripts\Init-Config.ps1 `
  -VpsHost <IP> -SshUser root -SshPort 22 `
  -ResHost <HOST> -ResPort <PORT> -ResUser <USER> -ResPass '<PASS>' `
  -InstallXray
~~~

它会：

1. 用 `ssh clash-vps` 把 `vps/bootstrap.sh` 和凭据文件传到 VPS 的 `/tmp`（600，读完即删）；
2. 在 VPS 上生成 UUID / REALITY 密钥对 / shortId，并让住宅代理访问 `ipinfo.io` 拿到**真实出口 IP + 城市**；
3. 把结果和默认值写进 `config.local.json`（已 gitignore），自动跑一遍 `Test-Config.ps1`；
4. 打印出口 IP、时区和下一步命令。

| 选项 | 作用 |
|---|---|
| `-InstallXray` | VPS 没装 xray 时执行官方安装脚本（要用户同意）；不加就要求已装好 |
| `-Sni <域名>` | 默认 `www.microsoft.com`；要选真实可访问、支持 TLS1.3 的站点 |
| `-Guest` | 开 8443 访客入口（默认关） |
| `-ResProtocol http` | 住宅代理只有 HTTP 时用 |
| `-ExpectedExitIp <IP>` | 住宅出口探测失败、但用户知道出口 IP 时手动指定 |
| `-DiscoveryPath <json>` | 不登录 VPS：用户在网页终端自己跑 bootstrap，把 JSON 给你 |
| `-Force` | 覆盖已有 config.local.json |
| `-OutPath <路径>` | 不写到默认位置（调试用） |

失败时的处理：

- `VPS 上没有 xray` → 加 `-InstallXray`，或让用户按 [docs/vps.md](docs/vps.md) 第 1 步装；
- `住宅代理从 VPS 连不上` → 账密/端口错，或白名单里没加 **VPS 公网 IP**（不是本机 IP）；
- `xxx 不是合法 …` → 把 Test-Config 的原文给用户，不要自己猜着改。

### 3.1 用户不让 agent 登录 VPS（可选路径）

让用户在 VPS 面板的网页终端里执行（脚本会依次问 5 个值，密码不回显）：

~~~bash
cd /tmp
curl -fsSL -o bootstrap.sh https://raw.githubusercontent.com/LHC0128/clash-config/main/vps/bootstrap.sh
bash bootstrap.sh
~~~

把输出里 `===CLASH-BOOTSTRAP-JSON===` 和 `===END===` 之间的内容存成 `discovery.json`，然后：

~~~powershell
.\scripts\Init-Config.ps1 -DiscoveryPath .\discovery.json `
  -VpsHost <IP> -ResHost <HOST> -ResPort <PORT> -ResUser <USER> -ResPass '<PASS>'
~~~

之后 VPS 部署也由用户自己按 [docs/vps.md](docs/vps.md) 做，你只负责 Windows 客户端。

---

## 4. 部署 VPS（生成配置之后，一条命令）

~~~powershell
.\scripts\Test-Config.ps1
.\scripts\Render-All.ps1
scp .\build\vps\config.json clash-vps:/tmp/xray-config.json
scp .\vps\deploy.sh clash-vps:/tmp/clash-deploy.sh
ssh clash-vps "bash /tmp/clash-deploy.sh /tmp/xray-config.json"
~~~

`deploy.sh` 做：备份到 `/root/xray-backup-*.json` → `xray run -test` → 替换 → 重启 → 校验监听 → `chattr +i` 上锁；
测试或启动失败会**自动回滚**。

原则：

1. 不要在用户没同意时重启 VPS、改防火墙、改 SSH 配置；
2. 不要在聊天里打印私钥 / UUID / 住宅账密；
3. 部署后确认 `ss -lntp` 有 `*:443` 和 `127.0.0.1:1080`，再从 VPS 本机验证住宅出口；
4. 用户不想让 agent 碰 VPS 时，只交付 `build/vps/config.json` + docs/vps.md，停在客户端安装前。

---

## 5. 安装客户端

用管理员 PowerShell：

~~~powershell
.\scripts\Install-All.ps1
~~~

- 需要 UAC / 「安装服务」时，告诉用户点「是」。
- 脚本会覆盖本机现有 Verge 配置（先自动备份到桌面），先确认用户接受。
- 安装完在 Verge 里选中生成的 profile，确认 TUN 开、系统代理关。
- 只装 Clash：加 `-SkipBrowser`。
- 不跑验收：不要加 `-SkipVerify`，除非用户明确要求。
- 默认是**隧道模式**：`ssh clash-vps` 别名已由 Add-SshKey 配好，Install-All 会自检；不通就按第 2 节修。
- 想回退 Clash 模式（不需要 SSH）：改 config.local.json 的 `browser.mode` 为 `clash`，重新 Render，再跑 Install-All。
- 不需要再跑旧的 `windows\setup-ssh-tunnel.ps1`；它会用另一把密钥覆盖同一个别名。

### 5.1 iPad / 手机交付（默认，不要额外问）

`Render-All.ps1` 已经生成独立的 iPad 接入包（443 里多一个 `email: ipad` 的独立 UUID）：

- `build/client/ipad-link.txt`：iPad 专用 `vless://` 链接
- `build/client/ipad-qr.png`：二维码

把二维码（或链接）交给用户，并说清楚三件事：

1. 手机 / iPad 装 **OneXray**（App Store，美区/非中国区 Apple ID）→ Servers → Add servers → 扫码；
2. 导入后把路由改成 **All traffic through VPN**（默认 Smart Routing 会把大陆站点直连，等于没全量走代理）；
3. 验证：`ipleak.net` 的 IP = `residential.expectedExitIp`；`api.ipify.org` 在 `split`（默认）下是 `vps.publicIp`，
   `full` 下也应是同一个住宅 IP。

完整步骤、防封 checklist、吊销：发 [docs/onexray.md](docs/onexray.md) 给用户。

**不要问「要不要手机二维码」**——默认就生成。二维码/链接就是凭据：私聊发，不要发群、不要放公开网盘。
手机 UUID 是独立的：要吊销就 `ipad.enabled=false`（或换 `ipad.uuid`）→ 重新 Render + 部署，电脑不受影响。

### 5.2 Hysteria2（QUIC/UDP）交付（默认开，不要额外问）

`Render-All.ps1` 默认还会生成第二个入口（服务端 sing-box 旁路 + 客户端手动切换组）：

- `build/vps/sing-box.json` + `build/vps/sing-box-hy2.service`：服务端配置，`vps/deploy.sh` 会自动装好；
- `build/client/hy2-link.txt`：两条 `hysteria2://` 链接（UDP 443 主 / UDP 8443 备）；
- `build/client/hy2-qr.png`：443 那条的二维码；
- 客户端 profile 里多了 `ENTRY` 组：`VPS`（TCP）/ `VPS-HY2` / `VPS-HY2-8443`，`Claude`/`AI`/`PROXY` 都跟随它。

部署时把证书域名（`build/summary.txt` 里的 `<VPS_IP>.sslip.io`）作为 `deploy.sh` 的第 3 个参数即可；详细说明发 [docs/hysteria2.md](docs/hysteria2.md)。
不要 HY2 就加 `-NoHy2`（或 `hy2.enabled=false`）重新生成；默认值不需要问用户。

---

## 6. 验收

~~~powershell
.\windows\verify-new-machine.ps1 -ConfigPath .\config.local.json
~~~

必须看到：

- Claude 出口 = `residential.expectedExitIp`
- 普通流量出口 = `vps.publicIp`（`split`，默认）／住宅 IP（`full`）
- TUN Meta Up；7897 / 9097 可连
- DNS Shield 生效；两个计划任务 Ready
- 专用浏览器（如果装了）预检 CHECK_OK

有 FAIL 就按 [docs/troubleshooting.md](docs/troubleshooting.md) 修，不要跳过。

---

## 7. 汇报给用户

只报脱敏信息：

~~~text
VPS: <host> (entry 443, ssh <user>)
Residential: <protocol>://<host>:<port>, 出口 <ip>, <city>/<country>
Routing: split（默认分流）/ full（可选全量住宅）
Client: profile localconfig, TUN Meta, mixed 7897
Browser: tunnel 模式, <浏览器>
手机: 独立 UUID，二维码 build/client/ipad-qr.png（OneXray 扫码）
Verify: X PASS / Y WARN / Z FAIL
~~~

不要报 UUID、私钥、密码、完整 authorized_keys。

---

## 8. 绝对不要做

- 不要复用示例 IP / UUID / 密钥。
- 不要把 `config.local.json`、`build/`、SSH 私钥提交到 git 或发到聊天。
- 不要把用户密码写进 config、脚本、日志或 git。
- 不要在未确认时装 Xray、重启 xray、改 VPS 的 SSH / 防火墙 / 其它服务。
- 不要用 SYSTEM / 服务账户跑安装。
- 不要用 Edge 做严格模式。
- 不要在验收 FAIL 时宣称完成。
- 不要为了「保险」把默认值再问一遍 —— 默认值就是答案。
- 不要把 `ipad-qr.png` / `ipad-link.txt` 发到群、公开网盘或截图里。
