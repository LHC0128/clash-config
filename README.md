# Clash + Claude 分流 + 断线保护 + 专用浏览器（可配置模板）

> 这是一个**给别人用的模板项目**：它不包含任何人的 VPS IP、住宅代理、UUID 或密钥。
> 你只需要提供 **VPS 的 SSH 账密**和 **静态住宅 IP 的账密**；UUID、REALITY 密钥、出口 IP、时区这些
> 由脚本在你的 VPS 上现场生成 / 探测，其余参数都有默认值。
>
> 如果你是 agent：先读 [AGENTS.md](AGENTS.md)。那里只有 8 个要问用户的值，其它别再问。

## 先买两样东西（含我的邀请码）

| 要买什么 | 链接 | 邀请码 |
|---|---|---|
| VPS（跑 Xray） | <https://my.racknerd.com/aff.php?aff=22764> | `aff=22764` |
| 静态住宅 IP（给 Claude 用） | <https://share.cliproxy.com/share/5qkahbobx> | `5qkahbobx` |

这两个是**我的邀请 / 分享链接**：你通过它们下单不会比原价贵，我会拿到一点返佣，用来维护这个项目。
不想用链接就直接去官网按原价买，买完流程完全一样。

买什么配置、下单后要记下哪几个值、IP 白名单怎么加，见 [docs/buy.md](docs/buy.md)。

## 这个项目解决什么

默认把 **Claude / OpenAI / Gemini / Google 系**（以及专用浏览器隧道入口的**全部**流量）固定从**静态住宅 IP** 出去，YouTube 与其余流量走自己的 VPS，国内站点直连；
想改成「服务器端全量住宅（所有流量都走住宅 IP）」，改一个配置项即可（见下面的「路由模式」）。
同时提供：

- Clash Verge Rev 的 TUN 全量接管（客户端规则按路由模式生成）
- Claude 桌面版 / 原生 Claude Code 的防火墙 kill-switch（只允许 TUN 出站）
- TUN 期间物理网卡 DNS Shield（防 DNS 泄漏）
- 独立 profile 的专用浏览器，强制代理、单出口住宅 + 首屏前全 target 时区/语言覆盖、出口 IP 校验、泄漏即杀
- 默认的 SSH 隧道模式：浏览器不经过 Clash，直接走 VPS 的 Xray `socks-local`（强制全量住宅单出口；没有 SSH 条件可回退 Clash 模式）
- **默认生成 iPad / 手机接入包**：443 加独立 UUID（`email: ipad`），生成 `build/client/ipad-link.txt` + `ipad-qr.png`，OneXray 扫码即用（见 [docs/onexray.md](docs/onexray.md)）
- **默认生成 Hysteria2（QUIC/UDP）第二入口**：UDP 443（备 8443），客户端 `ENTRY` 组一键切换；证书自动用 Let's Encrypt（sslip.io），移动网络/丢包时用（见 [docs/hysteria2.md](docs/hysteria2.md)）
- **可选 WireGuard 手机/iPad 备用入口**：VPS 旁路 `sing-box-wg`（UDP 51820）接入 Xray 同一套分流，系统原生 WireGuard 客户端导入即用（见 [docs/wireguard.md](docs/wireguard.md)）

~~~
你的 Windows ──TUN──► 你的 VPS（Xray / VLESS+REALITY + Hysteria2）
                        ├─ split（默认）Claude/AI 域名 & 专用浏览器隧道 ─► 你的静态住宅 IP（fail-closed）
                        │               YouTube / 其余 ─────────────────► VPS 直出
                        └─ full（可选） 全部出站 ───────────────────────► 你的静态住宅 IP（fail-closed）
~~~

## 路由模式：分流（默认）/ 可选全量住宅

| `routing.mode` | 服务端（Xray） | 客户端（Script.js） | 网站看到的出口 IP |
|---|---|---|---|
| `split`（**默认**） | Claude / OpenAI / Gemini / Google 系及专用浏览器隧道（`socks-local`）转给住宅；YouTube 与其余由 VPS 直出 | Claude/AI 分流 + 国内站点直连 | Claude/AI 与专用浏览器是**住宅 IP**，其它海外是 VPS IP，国内直连 |
| `full`（可选） | 除 blocked / 访客入口外，**所有出站**都转给住宅 | 只直连本机/局域网/保留地址，其余全部进 VPS | 全部是**住宅 IP** |

切换方法（两边必须一起换，只换一边会错配）：

1. 改 `config.local.json` 的 `routing.mode`（`split` / `full`）；
2. `.\scripts\Render-All.ps1` 重新生成 `build/`；
3. 重新部署 VPS 配置（`vps/deploy.sh`）；
4. 客户端重新选中 profile（或重跑 `.\scripts\Install-All.ps1`）。

> 切换到 `full` 全量模式会把**所有**流量（含国内站点、系统更新、视频）都算进住宅流量，按量计费的住宅代理要留意额度；
> 访客入口（8443）在两种模式下都保持 VPS 直出，不烧住宅流量。

## 你只需要回答 8 个值（其中 3 个有默认值）

| # | 值 | 默认 | 说明 |
|---|---|---|---|
| 1 | VPS 公网 IP | — | 开通邮件里的 IP |
| 2 | SSH 端口 | 22 | 一般不用改 |
| 3 | SSH 用户名 | root | 一般不用改 |
| 4 | SSH 密码 | — | 二选一：给密码（agent 自动装公钥）／不给（你粘一条命令） |
| 5 | 静态 IP 的 host | — | 面板里的 Proxy Host / Gateway |
| 6 | 静态 IP 的端口 | 1080 | 面板里的 Port；不是 1080 就按面板填 |
| 7 | 静态 IP 的用户名 | — | IP 白名单模式可留空 |
| 8 | 静态 IP 的密码 | — | 同上 |

**其余全部默认，不用回答**：

| 项 | 默认值 |
|---|---|
| Xray 入口 | 443（VLESS + REALITY + Vision） |
| UUID / REALITY 密钥对 / shortId | 在 VPS 上用 `xray` 现场生成 |
| SNI | `www.microsoft.com` |
| 访客入口 8443 | 关闭 |
| iPad / 手机（OneXray） | 默认开：443 加独立 UUID（`email: ipad`），生成 `ipad-link.txt` + `ipad-qr.png`；`-NoIpad` 关 |
| Hysteria2（QUIC/UDP） | 默认开：UDP 443（备 8443），随机密码，Let's Encrypt 证书（`<VPS_IP>.sslip.io` 自动推导）；生成 `sing-box.json` + `hy2-link.txt` + `hy2-qr.png`；`-NoHy2` 关 |
| 走住宅的流量 | **分流**（`routing.mode=split`，默认）：Claude / OpenAI / Gemini / Google 系及专用浏览器隧道入口走住宅，YouTube 与其余由 VPS 直出；可选 `full` 全量住宅 |
| 客户端端口 | 混合 7897 / 外部控制器 9097 |
| 节点名 / 组名 | VPS / PROXY / Claude / AI |
| Verge profile | `localconfig` / `generated.yaml` |
| 专用浏览器 | SSH 隧道模式（Add-SshKey 已配好别名）；自动选 ego lite → Chrome |
| 浏览器首页 | <https://claude403.com/check/>（出口检测页） |
| 时区 / 语言 | 跟住宅 IP 的城市走（如洛杉矶 → America/Los_Angeles / en-US） |

想改哪一项，跟 agent 说一句就行；不说就按上表。对应的开关看 `Get-Help .\scripts\Init-Config.ps1 -Full`。

## 给 agent 的快速开始

~~~powershell
# 0) 准备 SSH 免密（二选一）
.\scripts\Add-SshKey.ps1 -VpsHost <VPS_IP> -SshUser root -SshPort 22
.\scripts\Add-SshKey.ps1 -VpsHost <VPS_IP> -SshUser root -SshPassword '<密码>'

# 1) 生成 config.local.json（默认值 + 在 VPS 上现场探测）
.\scripts\Init-Config.ps1 -VpsHost <VPS_IP> -ResHost <HOST> -ResPort <PORT> -ResUser <USER> -ResPass '<PASS>' -InstallXray

# 2) 校验并生成 build/
.\scripts\Test-Config.ps1
.\scripts\Render-All.ps1

#    这一步同时生成 build/client/ipad-link.txt 和 build/client/ipad-qr.png（手机 / iPad 扫码用）

# 3) 部署 VPS（备份 → 校验 → 替换 → 重启 → 校验监听 → 加只读锁；HY2 证书自动签发）
scp .\build\vps\config.json clash-vps:/tmp/xray-config.json
scp .\build\vps\sing-box.json clash-vps:/tmp/sing-box.json
scp .\vps\deploy.sh clash-vps:/tmp/clash-deploy.sh
ssh clash-vps "bash /tmp/clash-deploy.sh /tmp/xray-config.json /tmp/sing-box.json <证书域名>"
#   证书域名在 build/summary.txt 里；不想要 HY2 就只传 /tmp/xray-config.json 一个参数

# 4) 安装 Windows 客户端（管理员 PowerShell）
.\scripts\Install-All.ps1
~~~

- `-InstallXray`：VPS 上没有 Xray 时执行官方安装脚本；不想让 agent 装就去掉，自己按 [docs/vps.md](docs/vps.md) 装。
- 不给 SSH 密码时，第 0 步会打印一条命令，让用户粘到 VPS 服务商面板的「网页终端 / VNC」里执行；装好后重跑同一条命令验证。
- 只想装 Clash、不装浏览器：`.\scripts\Install-All.ps1 -SkipBrowser`。
- 不想让 agent 登录 VPS：让用户在 VPS 面板的网页终端里跑 `vps/bootstrap.sh`（会依次问 5 个值），把输出的 JSON 存下来，再 `Init-Config -DiscoveryPath <json>`（见 AGENTS.md 第 3.1 节）。

## 配置怎么填（一般不用手填）

只有一个文件：**config.local.json**（含密钥，已被 .gitignore 忽略）。

- 正常流程由 `scripts/Init-Config.ps1` 生成，不需要手写；
- 想看每个字段的含义，打开 [config.example.json](config.example.json)；
- 手工改过之后必须重跑 `Test-Config.ps1` + `Render-All.ps1`，不要直接改 build/；
- **203.0.113.x / 198.51.100.x / 00000000-... 都是文档示例**，Test-Config 会拦住它们。

主要字段：

| 段 | 字段 | 说明 |
|---|---|---|
| vps | host / port / uuid / sni | VPS 地址、Xray 入口端口、VLESS UUID、REALITY SNI |
| vps | realityPublicKey / realityPrivateKey / realityShortId | REALITY 密钥对与 shortId；公钥给客户端，私钥只给服务端 |
| vps | sshPort / sshUser / sshKeyPath / sshAlias | 只用于部署和隧道，不写进客户端配置 |
| vps.guest | enabled / port / uuid | 可选访客入口，默认关闭 |
| residential | protocol / host / port / username / password | 静态住宅代理 |
| residential | expectedExitIp / country / city | 验收用；脚本会自动探测，必须与账号资料的城市一致 |
| routing | mode | `split`（默认，分流）或 `full`（可选，服务器端全量住宅）；改完要重新 Render 并同时更新 VPS 与客户端 |
| client | mixedPort / controllerPort / nodeName | 本机端口、节点名 |
| client | entryGroup | 入口切换组名，默认 `ENTRY` |
| hy2 | enabled / port / altPort | Hysteria2 开关与 UDP 端口（默认 443 / 8443） |
| hy2 | password / certDomain | HY2 密码；证书域名（默认由 VPS IP 推出 sslip.io，用自己的域名时填） |
| browser | mode / preferred / targetUrl / probeUrl | tunnel（默认）或 clash；浏览器；默认打开 claude403 检测页 |
| browser | timezone / locale | 专用浏览器下发的时区 / 语言 |

## VPS 端

完整步骤见 [docs/vps.md](docs/vps.md)。推荐用脚本：

1. `vps/bootstrap.sh`：在 VPS 上生成 UUID / REALITY 参数，并测住宅代理的真实出口 IP 和城市（只读，不改现有配置）；
2. `scripts/Init-Config.ps1`：把结果 + 默认值写进 config.local.json；
3. `scripts/Render-All.ps1`：生成 build/vps/config.json、build/vps/sing-box.json（HY2 默认开）；
4. `vps/deploy.sh`：备份 → `xray run -test` → 替换 → 重启 → 校验监听 → `chattr +i` 上锁；
   同时部署 sing-box 旁路（签发 Let's Encrypt 证书、启动 `sing-box-hy2`、放行 UDP 端口）；
5. 在 Windows 上验证住宅出口，再装客户端。

脚本会重启 xray、会改 `/usr/local/etc/xray/config.json`；**agent 必须先得到用户同意**，并且不要动 SSH / 防火墙 / 其它服务。

## 客户端安装做了什么

windows/install-client.ps1 会：

1. 停止 Clash Verge，备份现有配置到桌面；
2. 写入生成的 profile、Script.js、DNS 模板；
3. 打开 TUN、关闭系统代理、开启外部控制器；
4. 写 Edge/DNS 策略；
5. 安装 kill-switch / DNS shield 到 C:/ProgramData/ClashTools；
6. 注册两个计划任务；
7. 以普通权限启动 Verge。

之后在 Verge 里选中生成的 profile，允许「安装服务」，确认 TUN 开、系统代理关。

## 专用浏览器

- **隧道模式**（默认）：浏览器 → 127.0.0.1:1081 → SSH → VPS:1080（`socks-local` 强制单出口走住宅，不泄露第三方 RUM/beacon）。和 Clash 解耦，隧道断浏览器就打不开。
- **Clash 模式**（回退）：浏览器 → 127.0.0.1:7897 → Clash → VPS → 路由（`split` 按域名分流，`full` 全量住宅）。不需要 SSH，由 Clash 规则决定入口。

隧道模式需要的 `ssh clash-vps` 别名，[scripts/Add-SshKey.ps1](scripts/Add-SshKey.ps1) 已经写好并验证过，**不用再跑旧的 windows\setup-ssh-tunnel.ps1**。
切换模式只改 config.local.json 的 browser.mode，重新 Render，再重跑 Install-All。浏览器 profile/Cookie 不丢。
两种模式装好后浏览器默认都打开 <https://claude403.com/check/>（config.local.json 的 browser.targetUrl）。

没有 ego lite 时，到 <https://github.com/citrolabs/ego-lite> 下载 Windows 安装包；或用 Chrome。Edge 严格模式会被看门狗判死。

## 手机 / iPad（OneXray，默认就做）

`Render-All.ps1` 默认会生成**独立的 iPad 接入包**（443 入站加一个 `email: ipad` 的独立 UUID）：

- `build/client/ipad-link.txt`：`vless://` 链接（独立 UUID）
- `build/client/ipad-qr.png`：上面链接的二维码

手机装 **OneXray**（App Store，美区/非中国区 Apple ID）→ Servers → Add servers → 扫码；
连上后把路由改成 **All traffic through VPN**（OneXray 默认 Smart Routing 会把大陆站点直连）。

- Claude 出口 = `residential.expectedExitIp`（和电脑一致）
- 其它流量出口 = `vps.publicIp`（`split`，默认）／住宅 IP（`full`）
- 详细步骤、验证、防封、吊销：[docs/onexray.md](docs/onexray.md)

> 二维码就是节点凭据：不要发群、不要放公开图床。
> 独立 UUID 的好处是「只吊销手机、不动电脑」：`ipad.enabled=false` 或换 `ipad.uuid`，重新 Render + 部署即可。

## 断线保护（fail-closed）

| 层 | 保护对象 | 断线时 |
|---|---|---|
| Claude kill-switch（防火墙） | Claude 桌面版 / 原生 Claude Code | 只允许 TUN 出站；代理挂 = 断网 |
| TUN + Script.js 规则 | 所有走 Clash 的程序 | Claude 无 DIRECT 回落；其它程序随 TUN |
| 专用浏览器看门狗 | 浏览器整棵进程树 | 非代理连接/出口变化即判死 |
| DNS Shield + Edge 策略 | 系统 DNS / Edge 内置解析 | 物理网卡 DNS 指向 TUN，TUN 消失恢复 DHCP |

详细原理、验证命令和边界见 [docs/protection.md](docs/protection.md)。

**它不是系统级全机 kill-switch**：Verge 退出后，除 Claude 外的程序可能回到物理网卡直连。
需要全机 fail-closed 要另加 Windows 防火墙/WFP 规则，本项目默认不做。

## 运行时核对（只读）

安装完不能只看「能上网」，要按两份参考配置对**内核实际加载的运行时配置**逐字段、逐规则核对：

- 参考配置一：TUN（enable/stack/auto-route/dns-hijack）、嗅探（TLS/HTTP/QUIC）、DNS（fake-ip/fake-ip-filter/DoH/国内直连 DNS/nameserver-policy）、IPv6 关闭；
- 参考配置二（`routing.mode=split`，默认）：Claude 规则块（42 条）必须在所有规则最前、顺序一致，其后无 Claude 规则，末尾保留 MATCH；
  切到 `full` 时客户端只有 11 条「局域网直连 + MATCH」，参考二整段跳过并注明；**全局模式下规则不生效，同样跳过**；
- 6 项验收：系统代理关闭、Claude 是只含节点的手动选择组、模式=rule（全局出口=Claude/节点）、节点 UDP+XUDP、无机场订阅、无多余节点。

权威来源是服务模式 runtime config（`C:\ProgramData\clash-verge-service\users\<owner>\runtime\config.yaml`），再用 mihomo REST API 交叉验证；只读，不改设置。
输出表：项目 / 参考值 / 实际值 / 是否一致 / 不一致时被什么覆盖（Verge 界面、Script.js 覆写、订阅等）；全部一致才写「全部一致」。
判定口径、两份参考配置和表模板见 [docs/runtime-verification.md](docs/runtime-verification.md)。

## 目录

| 路径 | 作用 |
|---|---|
| config.example.json | 配置模板（文档示例值） |
| scripts\Add-SshKey.ps1 | 生成 SSH 密钥、写 ~/.ssh/config 别名、用密码装公钥或打印手动命令 |
| scripts\Init-Config.ps1 | 用最少的输入生成 config.local.json（默认值 + VPS 现场探测） |
| scripts\Test-Config.ps1 | 校验配置 |
| scripts\Render-All.ps1 | 生成 build/client 与 build/vps |
| scripts\Install-All.ps1 | 客户端 + 浏览器 + 验收 |
| vps\bootstrap.sh | VPS 上生成 UUID/REALITY 参数、测住宅出口（只读） |
| vps\deploy.sh | 备份 → 测试 → 替换 → 重启 → 校验 → 上锁 |
| scripts\New-QrPng.ps1 | 离线二维码生成（无第三方依赖；给节点链接出 PNG） |
| windows\ | Clash Verge 客户端安装、浏览器安装、SSH 隧道、验收 |
| templates\ | profile、Script.js、Xray 配置、DNS 模板 |
| docs\buy.md | 买 VPS / 静态住宅 IP（含邀请码）与要记录的字段 |
| docs\onexray.md | 手机 / iPad + OneXray 扫码教程、路由/验证/防封/吊销 |
| docs\hysteria2.md | Hysteria2（QUIC/UDP）第二入口说明与手动部署 |
| docs\wireguard.md | WireGuard 手机/iPad 系统原生客户端备用入口模板与部署指南 |
| docs\vps.md | 服务端部署步骤 |
| docs\protection.md | 断线保护原理、验证、边界 |
| docs\runtime-verification.md | 运行时配置核对标准（参考配置一/二 + 6 项验收） |
| docs\troubleshooting.md | 常见故障 |
| AGENTS.md | agent 的最小提问清单、默认值、命令与安全规则 |

## 安全

- **config.local.json 等于密码**：不要提交、不要发群、不要贴日志；本项目已把它加入 .gitignore。
- 不要提交 build/、任何 .zip、真实 IP/住宅账密/UUID/二维码。
- `ipad-qr.png` / `ipad-link.txt` 就是节点钥匙：扫码 = 拿到 UUID，别发群、别放公开图床。
- 新电脑单独生成 SSH 密钥，不要复制旧私钥；旧设备退役后从 VPS 的 authorized_keys 删除公钥。
- 住宅代理只用于合规用途；遵守服务商条款。

## License

MIT，见 [LICENSE](LICENSE)。
