# AGENTS.md — 给安装 agent 的作业单

> 你的任务：在这台 Windows 上，根据用户**自己的** VPS / 住宅代理 / REALITY 参数，生成并安装一套
> Clash + Claude 分流 + 断线保护 + 专用浏览器。
>
> **绝对不要复用本仓库的示例值。** 203.0.113.x、198.51.100.x、00000000-... 都是文档占位符。

## 0.1 先读保护说明

先读 [docs/protection.md](docs/protection.md)。安装前必须向用户说明：

- Claude 会被防火墙限制为只能走 TUN，代理挂了 Claude 会断网，这是预期；
- 专用浏览器发现泄漏会被关掉，不是 bug；
- 其它程序没有全机 kill-switch，Verge 退出后可能直连。

## 1. 开始前先确认

1. 用户是否已经有 **VPS**（能 SSH、能监听 443）？
2. 用户是否已经有 **住宅/静态代理**（SOCKS5 或 HTTP，知道出口 IP）？
3. 用户是否知道自己的 **REALITY 参数**（UUID、公钥、私钥、shortId、SNI）？
4. 目标只是 Claude，还是也包括 ChatGPT/Gemini/Google 系？
5. 专用浏览器用 **ego lite** 还是 Chrome？默认 SSH 隧道模式（需要能登录 VPS 加公钥）；没有条件再用 Clash 模式。

任何一项答不上来，先停下来解释它是什么、去哪个后台找；不要猜，不要编。
如果没有 VPS 或住宅代理，这个项目无法完成，直接告诉用户。

## 1. 收集配置（逐项问，不要一次甩 20 个问题）

### VPS

| 字段 | 问用户 |
|---|---|
| vps.host | VPS 的公网 IP 或域名 |
| vps.publicIp | VPS 的实际出口 IP（通常是同一个；有 CDN/转发时问清楚） |
| vps.sshPort / sshUser | SSH 端口、用户名（一般 22 / root） |
| vps.sshKeyPath | 本机私钥路径；没有就让用户先配 SSH 密钥，不要用密码明文落盘 |
| vps.sshAlias | 给这台 VPS 起个别名，例如 clash-vps；后面 SSH 隧道用它 |
| vps.port | Xray 入口端口，默认 443 |
| vps.uuid | VLESS UUID；没有就在 VPS 上 xray uuid 生成 |
| vps.sni | REALITY 的 SNI，例如 www.example.com；要选一个真实可访问的 TLS 站点 |
| vps.realityPublicKey | xray x25519 输出的 Public key |
| vps.realityPrivateKey | xray x25519 输出的 Private key（只用于服务端） |
| vps.realityShortId | 0-16 位十六进制，例如 openssl rand -hex 8 |
| vps.guest | 是否需要给朋友用的 8443 入口；不需要就 enabled=false |

### 住宅代理

| 字段 | 问用户 |
|---|---|
| residential.protocol | socks5 或 http |
| residential.host / port | 服务商面板给的网关地址和端口 |
| residential.username / password | 账密；如果是 IP 白名单，留空但要提醒用户把 VPS IP 加白 |
| residential.expectedExitIp | 面板显示的出口 IP；必须让用户确认是静态/独享 |
| residential.country / city | 必须与账号资料一致；城市不一致比机房 IP 更容易被风控 |
| residential.udp | 一般 false；住宅代理通常不支持 UDP |

提醒用户：如果 VPS 要访问住宅代理，住宅服务商的 IP 白名单里要加 **VPS 的公网 IP**，不是本机 IP。

### 客户端 / 浏览器

| 字段 | 默认 | 说明 |
|---|---|---|
| client.mixedPort | 7897 | 本机 Clash 混合端口 |
| client.controllerPort | 9097 | 外部控制器端口 |
| client.nodeName | VPS | 节点名；不要用别人的名字 |
| client.profileUid | localconfig | Verge profile 文件名，字母数字下划线短横线 |
| client.profileName | generated.yaml | Verge 里显示的名字 |
| browser.mode | tunnel | 默认 tunnel（需要先配 SSH 密钥并授权公钥）；clash 是不需要 SSH 的回退 |
| browser.preferred | ego | ego / chrome / edge / brave；Edge 不要用于严格模式 |
| browser.targetUrl | https://claude403.com/check/ | 打开浏览器时默认网址（出口检测页）|
| browser.probeUrl | https://claude.ai/cdn-cgi/trace | 必须能从期望住宅出口返回 ip= |
| browser.timezone / locale | America/Los_Angeles / en-US | 与账号资料一致 |

## 2. 写 config.local.json

- 从 config.example.json 复制，不要直接改 example。
- 用编辑器写，不要把密码 echo 到聊天/日志。
- 文件在项目根目录，已被 .gitignore 忽略。
- 如果用户不想把私钥路径写进文件，可以留空，但隧道模式会不可用。

## 3. 校验与生成

~~~powershell
.\scripts\Test-Config.ps1
.\scripts\Render-All.ps1
~~~

Test-Config.ps1 退出码 0 才继续；Render-All.ps1 生成 build/client 和 build/vps。
不要手工改 build/ 下的文件；改 config.local.json 后重新生成。

## 4. 部署 VPS（必须先得到用户同意）

按 [docs/vps.md](docs/vps.md) 执行。原则：

1. 先备份 VPS 现有的 Xray 配置。
2. 上传 build/vps/config.json 到临时路径，xray run -test 通过再替换。
3. 不要在用户没同意时重启 VPS、改防火墙、改 SSH 配置。
4. 不要在聊天里打印私钥/UUID/住宅账密。
5. 部署后确认：systemctl status xray、ss -lntp 有 443 和 127.0.0.1:1080。
6. 从 VPS 本机验证住宅出口；从 Windows 验证最终出口。

如果用户不想让你碰 VPS：只生成 build/vps/config.json，把 docs/vps.md 发给用户，停在客户端安装前。

## 5. 安装客户端

用管理员 PowerShell：

~~~powershell
.\scripts\Install-All.ps1
~~~

- 需要 UAC / 「安装服务」时，告诉用户点「是」。
- 脚本会覆盖本机现有 Verge 配置（先自动备份到桌面），先确认用户接受。
- 安装完在 Verge 里选中生成的 profile，确认 TUN 开、系统代理关。
- 只装 Clash：加 -SkipBrowser。
- 不跑验收：不要加 -SkipVerify，除非用户明确要求。
- 默认隧道模式：先跑 windows\setup-ssh-tunnel.ps1，让用户把公钥加到 VPS，再跑 Install-All；否则会在 SSH 检查处停下。

## 6. 验收

~~~powershell
.\windows\verify-new-machine.ps1 -ConfigPath .\config.local.json
~~~

必须看到：

- Claude 出口 = residential.expectedExitIp
- 普通流量出口 = vps.publicIp
- TUN Meta Up；7897 / 9097 可连
- DNS Shield 生效；两个计划任务 Ready
- 专用浏览器（如果装了）预检 CHECK_OK

有 FAIL 就按 [docs/troubleshooting.md](docs/troubleshooting.md) 修，不要跳过。

## 7. 汇报给用户

只报脱敏信息：

~~~
VPS: <host> (entry <port>, ssh <user>)
Residential: <protocol>://<host>:<port>, expected <ip>, <city>/<country>
Client: profile <uid>, TUN Meta, mixed 7897
Browser: <mode>, <browser>
Verify: X PASS / Y WARN / Z FAIL
~~~

不要报 UUID、私钥、密码、完整 authorized_keys。

## 8. 绝对不要做

- 不要复用示例 IP/UUID/密钥。
- 不要把 config.local.json、build/、SSH 私钥提交到 git 或发到聊天。
- 不要在未确认时改 VPS 的 SSH/防火墙/其它服务。
- 不要用 SYSTEM/服务账户跑安装。
- 不要用 Edge 做严格模式。
- 不要把用户密码写进脚本或日志。
- 不要在验收 FAIL 时宣称完成。
