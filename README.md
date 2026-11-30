# Clash + Claude 分流 + 断线保护 + 专用浏览器（可配置模板）

> 这是一个**给别人用的模板项目**：它不包含任何人的 VPS IP、住宅代理、UUID 或密钥。
> 每个使用者需要提供自己的 VPS、住宅代理和 REALITY 参数，脚本会生成属于他的客户端与服务端配置。
>
> 如果你是 agent：先读 [AGENTS.md](AGENTS.md)，按里面的问题清单向用户收集配置，再执行。

## 这个项目解决什么

把 Claude / AI 流量固定从**静态住宅 IP** 出去，其它流量走自己的 VPS；同时提供：

- Clash Verge Rev 的 TUN 全量接管与客户端分流规则
- Claude 桌面版 / 原生 Claude Code 的防火墙 kill-switch（只允许 TUN 出站）
- TUN 期间物理网卡 DNS Shield（防 DNS 泄漏）
- 独立 profile 的专用浏览器，强制代理、出口 IP 校验、泄漏即杀
- 默认的 SSH 隧道模式：浏览器不经过 Clash，直接走 VPS 的 Xray socks（没有 SSH 条件可回退 Clash 模式）

~~~
你的 Windows ──TUN──► 你的 VPS（Xray / VLESS+REALITY）
                        ├─ Claude / AI 域名 ──► 你的住宅代理（fail-closed）
                        ├─ YouTube ──────────► VPS 直出
                        └─ 其余 ─────────────► VPS 直出
~~~

## 你需要准备

| 项 | 说明 |
|---|---|
| Windows 10/11 x64 | 客户端只支持 Windows |
| 一台 VPS | 能 SSH、能监听 443；Ubuntu/Debian 最好 |
| 一个住宅代理 | SOCKS5 或 HTTP，最好支持账号密码；需要知道期望出口 IP |
| REALITY 参数 | UUID、公钥、私钥、shortId、SNI；没有就在 VPS 上用 xray 生成 |
| 目标域名 | 默认是 Claude / Anthropic / ChatGPT / Gemini / Google 系，可按需改 templates/Script.js |
| 浏览器 | 推荐 ego lite；Chrome 可用；Edge 不能用于严格模式 |

## 给 agent 的快速开始

~~~powershell
# 1. 读 AGENTS.md，向用户要配置；把 config.example.json 复制成 config.local.json 并填写
Copy-Item .\config.example.json .\config.local.json

# 2. 校验配置（不会打印密码）
.\scripts\Test-Config.ps1

# 3. 生成客户端与 VPS 配置
.\scripts\Render-All.ps1

# 4. 按 docs/vps.md 把 build\vps\config.json 部署到用户 VPS
#    然后回到 Windows，用管理员 PowerShell：

# 5. 安装客户端 + 专用浏览器 + 验收
.\scripts\Install-All.ps1
~~~

Install-All.ps1 需要管理员权限；它会覆盖本机现有 Verge 配置（先自动备份到桌面）。
如果用户只想装 Clash、不装浏览器：**.\scripts\Install-All.ps1 -SkipBrowser**。
如果只想生成配置、暂不安装：只跑 **Render-All.ps1**。

## 配置怎么填

只有一个文件：**config.local.json**（从 config.example.json 复制，已被 .gitignore 忽略）。

| 段 | 字段 | 说明 |
|---|---|---|
| vps | host / port / uuid / sni | VPS 公网地址、Xray 入口端口、VLESS UUID、REALITY SNI |
| vps | realityPublicKey / realityPrivateKey / realityShortId | REALITY 密钥对与 shortId；公钥给客户端，私钥只给服务端 |
| vps | host / sshPort / sshUser / sshKeyPath / sshAlias | 部署和隧道用；不会写进客户端配置 |
| vps.guest | enabled / port / uuid | 可选访客入口；不需要就 enabled=false |
| residential | protocol / host / port / username / password | 你的住宅代理 |
| residential | expectedExitIp / country / city | 用来验收；必须与账号资料的城市一致 |
| client | mixedPort / controllerPort / nodeName | 本机端口、节点名 |
| client | profileUid / profileName | Verge profile 的 uid 与显示名 |
| browser | mode / preferred / targetUrl / probeUrl | tunnel（默认）或 clash；浏览器默认打开 claude403 检测页；目标站与探针 |
| browser | timezone / locale | 专用浏览器下发的时区/语言 |

**203.0.113.x** 和 **198.51.100.x** 是文档示例地址，必须换掉；Test-Config.ps1 会拦住它们。

## VPS 端

完整步骤见 [docs/vps.md](docs/vps.md)。核心是：

1. 在 VPS 上生成 UUID 和 REALITY 密钥；
2. 把生成值填进 config.local.json；
3. Render-All.ps1 生成 build/vps/config.json；
4. 上传到 VPS，xray run -test，重启服务，chattr +i 上锁；
5. ss -lntp 确认 443 和 127.0.0.1:1080；从 Windows 验证住宅出口。

本项目的脚本**不会自动修改你的 VPS**；agent 需要按 docs/vps.md 执行，并且先在聊天里得到用户确认。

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

- **隧道模式**（默认）：浏览器 → 127.0.0.1:1081 → SSH → VPS:1080 → VPS 分流。和 Clash 解耦，隧道断浏览器就打不开；国内/国外都从 VPS 出。
- **Clash 模式**（回退）：浏览器 → 127.0.0.1:7897 → Clash → VPS → 住宅。不需要 SSH；由 Clash 规则分流。

默认隧道模式第一次要先运行 windows\setup-ssh-tunnel.ps1，把新电脑公钥加到 VPS，再跑 Install-All；否则 Install-All 会停在 SSH 检查。
切换模式只改 config.local.json 的 browser.mode，重新 Render，再重跑 Install-All。浏览器 profile/Cookie 不丢。
两种模式装好后浏览器默认都打开 https://claude403.com/check/（config.local.json 的 browser.targetUrl）。

没有 ego lite 时，到 https://github.com/citrolabs/ego-lite 下载 Windows 安装包；或用 Chrome。Edge 严格模式会被看门狗判死。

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

安装完不能只看"能上网"，要按两份参考配置对**内核实际加载的运行时配置**逐字段、逐规则核对：

- 参考配置一：TUN（enable/stack/auto-route/dns-hijack）、嗅探（TLS/HTTP/QUIC）、DNS（fake-ip/fake-ip-filter/DoH/国内直连 DNS/nameserver-policy）、IPv6 关闭；
- 参考配置二：Claude 规则块（42 条）必须在所有规则最前、顺序一致，其后无 Claude 规则，末尾保留 MATCH；**全局模式下规则不生效，参考二整段跳过并注明**；
- 6 项验收：系统代理关闭、Claude 是只含节点的的手动选择组、模式=rule（全局出口=Claude/节点）、节点 UDP+XUDP、无机场订阅、无多余节点。

权威来源是服务模式 runtime config（`C:\ProgramData\clash-verge-service\users\<owner>\runtime\config.yaml`），再用 mihomo REST API 交叉验证；只读，不改设置。
输出表：项目 / 参考值 / 实际值 / 是否一致 / 不一致时被什么覆盖（Verge 界面、Script.js 覆写、订阅等）；全部一致才写「全部一致」。
判定口径、两份参考配置和表模板见 [docs/runtime-verification.md](docs/runtime-verification.md)。

## 目录

| 路径 | 作用 |
|---|---|
| config.example.json | 配置模板（文档示例值） |
| scripts/Test-Config.ps1 | 校验配置 |
| scripts/Render-All.ps1 | 生成 build/client 与 build/vps |
| scripts/Install-All.ps1 | 客户端 + 浏览器 + 验收 |
| windows/ | Clash Verge 客户端安装、浏览器安装、SSH 隧道、验收 |
| templates/ | profile、Script.js、Xray 配置、DNS 模板 |
| docs/vps.md | 服务端部署步骤 |
| docs/protection.md | 断线保护原理、验证、边界 |
| docs/runtime-verification.md | 运行时配置核对标准（参考配置一/二 + 6 项验收） |
| docs/troubleshooting.md | 常见故障 |
| AGENTS.md | agent 的提问清单与安全规则 |

## 安全

- **config.local.json 等于密码**：不要提交、不要发群、不要贴日志；本项目已把它加入 .gitignore。
- 不要提交 build/、任何 .zip、真实 IP/住宅账密/UUID/二维码。
- 新电脑单独生成 SSH 密钥，不要复制旧私钥；旧设备退役后从 VPS 的 authorized_keys 删除公钥。
- 住宅代理只用于合规用途；遵守服务商条款。

## License

MIT，见 [LICENSE](LICENSE)。
