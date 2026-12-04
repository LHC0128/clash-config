# 运行时配置独立核对（只读）

> 目的：不看配置文件、只看**代理客户端内核实际加载的运行时配置**，逐字段、逐规则对照两份参考配置，
> 并核对 6 项验收。全程只读，不改任何设置。
> 本文件是通用标准；节点名、端口、期望出口 IP 等具体值以 `config.local.json` / 生成后的 profile 为准。

## 1. 客户端与数据来源

| 项 | 怎么查 |
|---|---|
| 客户端 | `C:\Program Files\Clash Verge\clash-verge.exe` 的 `FileVersion`（本项目要求 Clash Verge Rev 2.5.10+） |
| 内核 | mihomo `/version`（本项目用 Verge 自带 verge-mihomo，要求 1.19.x+） |
| 权威运行时配置 | `C:\ProgramData\clash-verge-service\users\<owner>\runtime\config.yaml` —— 服务模式实际交给内核的文件，**不是** Verge 界面上那份 |
| 交叉验证 | 内核 REST API `http://127.0.0.1:<controllerPort>`（`external-controller` + `secret`）：`/version` `/configs` `/rules` `/proxies` `/providers/proxies` |
| 系统状态 | 注册表 `HKCU\...\Internet Settings`、`netsh winhttp show proxy`、计划任务、网卡 |

只读原则：只用 GET/读取类操作；不 PUT、不改 Verge 设置、不重启内核。

## 2. 判定口径

- **参考配置一**（TUN / 嗅探 / DNS / IPv6）：每个字段都比，值必须一致。
- **参考配置二**（分流规则）：**在 `routing.mode=split`（默认）时核对**。此时 `mode: rule` 逐条比，Claude 规则块
  （本项目 42 条）必须在所有规则最前、顺序一致，其后不得再出现 Claude 规则；末尾保留 `MATCH`。
  **切换到 `routing.mode=full`（可选，服务器端全量住宅）时客户端只注入 11 条规则**（Anthropic IPv6 拒绝 + 本机/局域网/
  Tailscale 直连 + `MATCH`），没有 Claude 块，参考二整段跳过并在表里注明「full 模式，规则由服务端统一转住宅」。
  **切到 mihomo 的全局模式（mode: global）时规则同样不生效，参考二也整段跳过并注明。**
- 客户端语法不同按语义对应（如 `dns-hijack: any:53`、端口范围 `8080-8880`）。
- **6 项验收**：① 系统代理关闭；② Claude 是只含节点 `<nodeName>` 的手动选择组（无 DIRECT/自动测速/故障转移，当前选中该节点）；
  ③ 模式=rule，且全局模式下 GLOBAL 出口是 Claude 组或 `<nodeName>`；④ 节点 `udp: true` 且 UDP 封装 XUDP；
  ⑤ 无机场订阅；⑥ 除该节点外没有别的代理节点。

## 3. 输出表格式

| 项目 | 参考值 | 实际值 | 是否一致 | 不一致时被什么覆盖 |
|---|---|---|---|---|
| … | … | … | 一致 / 不一致 | Verge 界面设置 / Script.js 覆写 / 机场订阅 / 内核版本差异 |

全部一致时明确写 **「全部一致」**；有偏差时在最后一列写清覆盖来源（最常见：Verge 的 TUN/DNS 界面开关、
全局扩展脚本 `Script.js`、机场订阅 provider、内核旧版本不支持某字段）。

## 4. 参考配置一：TUN、嗅探、DNS 和 IPv6

本项目模板（`templates/Script.js` / `templates/dns_config.yaml`）生成的运行时应当是：

```yaml
ipv6: false

tun:
  enable: true
  stack: mixed
  auto-route: true
  dns-hijack: [any:53]

sniffer:
  enable: true
  force-dns-mapping: true
  parse-pure-ip: true
  override-destination: true
  sniff:
    TLS: {ports: [443, 8443]}
    HTTP: {ports: [80, 8080-8880]}
    QUIC: {ports: [443]}

dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter: ['+.lan', '+.local', 'geosite:private']
  default-nameserver: [223.5.5.5, 119.29.29.29]
  proxy-server-nameserver: ['https://223.5.5.5/dns-query']
  nameserver:                       # 走代理的域名：split 用 Claude 组，full 用 PROXY 组
    - 'https://1.1.1.1/dns-query#Claude'
    - 'https://8.8.8.8/dns-query#Claude'
  direct-nameserver:
    - https://223.5.5.5/dns-query
    - https://doh.pub/dns-query
  nameserver-policy:
    '+.lan,+.local': system
```

## 5. 参考配置二：分流规则（`routing.mode=split`，默认）

> 切换到 `routing.mode=full`（可选全量住宅）下不适用：客户端只有 11 条「本机/局域网直连 + MATCH」，Claude 走住宅靠服务端
> 全量转发出站保证（见 `build/vps/config.json` 最后一条 `network=tcp,udp → residential`）。

`find-process-mode: always`，并且 Claude 规则块必须在所有规则最前。Claude 块的权威来源是
`templates/Script.js`（注入到 profile 后为 42 条），内容与顺序：

- 第 1 条：`IP-CIDR6,2607:6bc0::/32,REJECT,no-resolve`
- 核心域名：`anthropic.com / claude.ai / claude.com / clau.de / claudemcpclient.com / claudemcpcontent.com / claudeusercontent.com`
- CDN：`anthropic.com.cdn.cloudflare.net`、`servd-anthropic-website.b-cdn.net`
- 认证/内容：`anthropic.auth0.com`、`anthropic-com.ghost.io`、`challenges.cloudflare.com`、`hcaptcha.com`、`withpersona.com`
- 监控：`sentry.io`、`statsigapi.net`、`segment.io`、`growthbook.io`、`browser-intake-us5-datadoghq.com`、`DOMAIN-KEYWORD,datadog/sentry/sift`
- 支付：`stripe.com / stripe.network / stripecdn.com`
- 客服：`intercom.io / intercomcdn.com / usefathom.com`
- 分类：`GEOSITE,anthropic`、`GEOSITE,category-ntp`
- 检测页：`claude403.com`、`ipleak.net`、`browserleaks.com`、`stun.l.google.com`、`stun.cloudflare.com`
- IP/ASN 兜底：`IP-CIDR,160.79.104.0/21`、`IP-ASN,399358`
- 进程兜底：`PROCESS-PATH-REGEX`（macOS Claude.app 包内）、`PROCESS-NAME-REGEX`（`claude(.exe)`）、
  `PROCESS-NAME-REGEX`（claude helper）、`PROCESS-PATH-REGEX`（`.local/share/claude/versions/`）

块之后保留其它规则（AI、国内直连、内网等）和最终 `MATCH`；Claude 块的**顺序和内容**不能变，
新增 Claude 规则必须加在块内并同步更新审计脚本。

## 6. 结果记录

| 日期 | 客户端/内核 | 结论 | 备注 |
|---|---|---|---|
| （安装后填写） | | | |

> 建议每次换机/升级 Verge 内核、改 `Script.js`、换订阅后重跑一次核对。

## 7. 核对示例

```powershell
# 读运行时配置（管理员）
$svc = 'C:\ProgramData\clash-verge-service'
$owner = Get-Content "$svc\active-owner.json" -Raw | ConvertFrom-Json
$rt = "$svc\users\$($owner.owner_key)\runtime\config.yaml"
Get-Content $rt -Raw

# 读内核 API（端口/secret 从生成后的 config.yaml 里取）
$h = @{ Authorization = 'Bearer <secret>' }
Invoke-RestMethod 'http://127.0.0.1:9097/configs' -Headers $h
Invoke-RestMethod 'http://127.0.0.1:9097/proxies' -Headers $h
Invoke-RestMethod 'http://127.0.0.1:9097/rules'   -Headers $h
```
