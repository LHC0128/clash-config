# 断线保护（fail-closed）说明

> 一句话：代理、隧道或住宅出口断了，Claude 和专用浏览器应该**失败**，而不是悄悄走物理网卡。
> 这个项目保护的是 **Claude 系程序 + 专用浏览器 + DNS**，**不是**系统级全机 kill-switch。

## 四层保护

| 层 | 组件 | 保护对象 | 断线时 |
|---|---|---|---|
| 1 | Claude kill-switch（Windows 防火墙） | Claude 桌面版 / 原生 Claude Code | 直接断网 |
| 2 | TUN + Script.js 规则 | 所有走 Clash 的程序 | Claude 无 DIRECT 回落；其它程序看 TUN |
| 3 | 专用浏览器看门狗 | 专用浏览器整棵进程树 | 先断隧道/杀浏览器 |
| 4 | DNS Shield + Edge 策略 | 系统 DNS / Edge 内置解析器 | 物理网卡 DNS 指向 TUN，TUN 消失后恢复 DHCP |

## 1. Claude kill-switch

脚本：windows/scripts/claude-killswitch.ps1
计划任务：Claude-KillSwitch-Repair（SYSTEM，Highest，登录 + 每 2 分钟（轻量指纹缓存，每 30 分钟全量校验）+ MSIX/AppX 部署完成事件触发（EventID 400/854））

做法：

- 找出 Claude 桌面版（Appx 或独立安装目录）、原生 claude.exe 以及正在运行的 Claude 相关进程路径；
- 为每个程序建两类出站规则：
  - Allow：只允许从 TUN 网卡（默认 Meta）出站；
  - Block：在每一块物理网卡上阻断；
- 额外在每块物理网卡上按 Anthropic 专属 IP 段（`160.79.104.0/21`、`2607:6bc0::/32`）建 `Program=Any` 出站 Block 规则作为 0 秒路径无关兜底；即使本机未发现 Claude 二进制文件，仍会维护该 IP 段规则（仅 IP 段模式下 `Verify` 返回 `OK`）；
- 计划任务以 **SYSTEM（Session 0）** 后台静默运行，避免 2 分钟轮询在交互桌面闪出控制台窗口；脚本内部通过 `Get-AppxPackage -AllUsers`、`WindowsApps\Claude_*`、`C:\Users\*` 与运行进程扫描兼容 SYSTEM 上下文。

验证：

~~~powershell
Get-NetFirewallRule -Group 'Claude-KillSwitch-Allow','Claude-KillSwitch-Block' |
  Select-Object DisplayName,Enabled,Direction,Action
powershell -ExecutionPolicy Bypass -File .\windows\scripts\claude-killswitch.ps1 -Action Verify
~~~

预期：RESULT: OK，规则数量 = 程序数 × (1 个 Allow + 物理网卡数 个 Block) + 物理网卡数 × 2 条 Anthropic IP 段 Block。

边界：

- 只覆盖 Claude 桌面版和原生 claude.exe；npm/node 版 Claude Code 仅在连接 Anthropic 专属 IP 段时受物理网卡阻断保护，不阻断 `node.exe`（防止误伤其它 Node 程序）。
- 管理员可以改防火墙；这不是内核级保护。
- 若更新后安装路径变化，会由 AppX 部署事件或 2 分钟轮询自动补齐（也可手动跑一次 `-Action Apply`）。

## 2. TUN 与客户端规则

- Verge 打开 TUN，所有程序默认进 TUN；
- 路由模式由 `config.local.json` 的 `routing.mode` 决定（默认 `split`）：
  - **split（分流，默认）**：Claude 域名 / Anthropic IP 段 / Claude 进程固定到 Claude 组，OpenAI / Gemini / Google 系固定到 AI 组，国内站点直连；
    VPS 端把 Claude/AI 域名以及专用浏览器隧道入口（`socks-local`）转到住宅，YouTube 与其余走 VPS 直出；住宅不可用时住宅规则**直接失败**，不回落 VPS 直出。
  - **full（服务器端全量住宅，可选）**：Script.js 只让本机/局域网/保留地址直连，其余全部进 VPS；
    VPS 端把所有出站转到住宅；住宅不可用时**直接失败**，不回落 VPS 直出。
- 两种模式下 Claude 组都只有 VPS 节点，没有 DIRECT、没有其它国家节点，也不会回落直连；
- DNS 使用 fake-ip，目标域名由代理解析，减少本地 DNS 查询。

边界：

- TUN 在时保护所有程序；Verge 退出后 TUN 消失，其它程序会回到物理网卡直连。
- 所以第 1 层只保护 Claude；其它程序没有全机防火墙兜底。

## 3. 专用浏览器看门狗

启动前：

- 代理端口必须可连；
- 经代理请求 ProbeUrl，返回 IP 必须等于 ExpectExitIP；
- 浏览器必须存在（ego lite / Chrome；Edge 不适合严格模式）。

启动参数：

- --proxy-server 强制代理；
- --proxy-bypass-list=<-loopback> 阻止绕过回环；
- --host-resolver-rules 阻止本机 DNS 解析；
- --disable-quic 禁 QUIC；
- --force-webrtc-ip-handling-policy=disable_non_proxied_udp 禁非代理 UDP。

运行中：

- 每 2 秒扫描整棵进程树的 TCP 连接；只要有一条不是发往代理入口/回环，判死；
- 每 20 秒重新查一次出口 IP；变了判死；连续 3 次查不到才判死（防抖动）；
- 判死顺序：Clash 模式直接杀浏览器；隧道模式先杀自己拉起的 ssh 隧道，再杀浏览器；
- 弹窗 + 写 logs/launcher.log，退出码 1。

边界：

- 只看 TCP；UDP 由启动参数挡，但别的组件用 UDP 直连看不到。
- 轮询有约 2~3 秒窗口；不是内核级阻断。
- 管理员/其它提权程序可以绕过；不要用管理员运行浏览器。

## 4. DNS Shield

脚本：windows/scripts/tun-dns-shield.ps1
计划任务：Clash-TunDnsShield（SYSTEM，登录 + 每 1 分钟）

- TUN Up 且 198.18.0.2 DNS 可应答时，把每块物理网卡的 DNS 改成 198.18.0.2；
- TUN 消失或 DNS 不应答时，在把物理网卡 DNS 恢复为 DHCP **之前**先同步触发一次 `claude-killswitch.ps1 -Action Repair`，确保最新路径的阻断规则落地后再恢复 DHCP，避免客户端崩溃留下僵尸网卡或旧规则窗口；
- Registry 策略关掉 Edge 的内置 DNS 客户端 / DoH，减少浏览器绕过系统 DNS。

验证：

~~~powershell
powershell -ExecutionPolicy Bypass -File .\windows\scripts\tun-dns-shield.ps1 -Action Status
Get-DnsClientServerAddress -AddressFamily IPv4 |
  Where-Object { $_.ServerAddresses -contains '198.18.0.2' }
~~~

边界：

- 应用自带 DoH/硬编码 DNS 仍可能绕过系统解析；浏览器由 TUN + 代理参数接管。
- 这不是 DNSSEC/防投毒，只是防泄漏。

## 断线场景

| 场景 | Claude | 其它程序 | 专用浏览器 |
|---|---|---|---|
| Verge 退出 / TUN 消失 | 防火墙阻断，断网 | 回物理网卡直连 | 代理端口消失，预检/看门狗判死 |
| VPS 443 不通 | 断网（fail-closed） | 断网 | 代理不可用，判死 |
| 住宅代理挂了 | Claude 断网 | full：全部断网（fail-closed）；split：走 VPS 直出 | 出口 IP 不符，判死 |
| SSH 隧道断 | 不受影响（走 Clash） | 不受影响 | 隧道模式：先断隧道再杀浏览器 |
| 物理网卡 DNS 泄漏 | DNS Shield 指向 TUN | 同左 | 浏览器本身不本机解析 |

## 它不保护什么

- **不是全机 kill-switch**：Verge 退出后，除 Claude 外的程序可能直连。
- 不覆盖所有 UDP 泄漏；只覆盖浏览器启动参数和 TUN 能管的范围。
- 不防管理员/内核级绕过，也不防恶意本地程序。
- 不覆盖移动端；iPad/Android 需要各自的系统 VPN kill switch。

## 如果你需要全机 fail-closed

需要额外的 Windows 防火墙默认出站阻断或 WFP 规则，并保证 Clash 服务/TUN 永远先于其它程序启动。
这属于另一套系统级方案，本项目没有默认做，避免把用户锁在断网状态。

## agent 要怎么说

安装前告诉用户：

- Claude 会被防火墙限制为只能走 TUN；代理挂了 Claude 会断网，这是预期。
- 专用浏览器发现泄漏会被关掉，不是 bug。
- 其它程序没有全机保护；需要全机保护要另做系统级规则。

验收时至少确认：

- kill-switch Verify = OK 或 SKIP（没装 Claude）；
- DNS Shield 物理网卡 DNS = 198.18.0.2；
- 专用浏览器 -CheckOnly = CHECK_OK；
- Claude 出口 = 住宅 IP；普通出口 = VPS IP（`routing.mode=split`，默认）或住宅 IP（`routing.mode=full`）。
