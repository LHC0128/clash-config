# 手机 / iPad 接入：OneXray 扫码（默认生成）

> 本项目**默认就生成**主节点的链接和二维码：`build/client/xray-link.txt`、`build/client/xray-qr.png`。
> 在 iPhone / iPad 上装 **OneXray**，扫码导入即可；所有流量走你的 VPS，Claude 流量在服务端被分流到静态住宅 IP。
>
> 生成的是**主节点**（`vps.uuid`，和 Windows 客户端同一个 UUID）。一台手机一个二维码就够了；
> 想给手机单独一个可吊销的 UUID，见第 11 节（可选）。

## 1. 前提

1. VPS 已经部署了这次生成的 `build/vps/config.json`（443 入站、REALITY 参数都对）；
2. 电脑上已经跑过 `Render-All.ps1`，`build/client/` 里有：

| 文件 | 内容 | 注意 |
|---|---|---|
| `build/client/xray-link.txt` | `vless://` 链接 | **含凭据**，别发群、别提交 |
| `build/client/xray-qr.png` | 上面链接的二维码 | 同上 |

二维码只是把链接画成图，**扫到 = 拿到节点**，按密码对待。`build/` 已被 `.gitignore` 忽略。

## 2. 装 OneXray

- App Store（需要美区 / 非中国区 Apple ID）：<https://apps.apple.com/us/app/onexray/id6745748773>
- 备选：**Happ**（同样内置 Xray-core，闭源）

为什么推荐 OneXray：它内置 Xray-core，跟服务端同源。近年的 Xray-core（26.x）REALITY 要求客户端
在 ClientHello 里带 `X25519MLKEM768`；老客户端（部分 sing-box 系、旧版 Shadowrocket/Stash 等）
会出现「显示已连接、但所有网页打不开」。如果已经装了别的客户端，可以先试；不行就换 OneXray。

## 3. 扫码导入

1. 电脑上双击打开 `build/client/xray-qr.png`（看大图）；
2. 手机打开 OneXray → **Servers** → **Add servers** → **Scan QR code**，对着电脑屏幕扫；
   或者把 `xray-link.txt` 里那行 `vless://...` 复制到手机（备忘录 / 隔空投送 / 自己的聊天窗口），
   在 OneXray 里选 **Paste link**。
3. 节点名是 `client.nodeName`（默认 `VPS`）；服务器 `你的VPS:443`，传输 **REALITY**，SNI 是 `vps.sni`。

> 二维码 / 链接 = 凭据。不要截图发群、不要放公开网盘；要给别人用，就给他单独加一个 UUID（第 11 节）。

## 4. 路由：必须「全量走 VPN」

OneXray 默认的 **Smart Routing** 会把中国大陆站点**直连**（Direct region = Mainland China），
那不是全量代理。两种改法任选其一（推荐 ①）：

1. 在 **Connect** 页的路由/策略选择里选 **All traffic through VPN**；
2. 或者 **Routing → Smart Routing → Edit**：把 **Direct region 清空**，保存；
   更严格的话，把 Apple services / Microsoft services 的直连也关掉（不影响 Claude，只是这些流量也绕服务器）。

**不要**加「绕过大陆 / 国内直连」的自定义规则 —— 那会让一部分流量不走服务器。

## 5. VPN Tunnel（iOS 系统 VPN）

在 **Connect → VPN Tunnel** 里：

| 开关 | 建议 | 说明 |
|---|---|---|
| Capture all traffic | **开**（默认关） | 让系统真的把全部流量交给 VPN；会生成 4 个系统例外（局域网/蜂窝服务/APNs/与 Apple 设备通信），保持默认 |
| Always on | **开**（默认关） | 断线自动重连；这是 iOS 的按需连接，不是 MDM 的强制 Always-On |
| Use IPv6 | **建议开** | VPS 没有 IPv6 出口，隧道内 IPv6 会失败，不会泄漏；服务端也会 REJECT Claude 的 IPv6 段 |
| DNS | **保持默认** | All via VPN 只用代理 DNS（默认 `tcp://8.8.8.8`），经隧道解析 |
| Disconnect VPN on these Wi-Fi | **不要填**家里/公司的 Wi-Fi | 填了等于在这些网络下自动关 VPN |

## 6. 连接

**Connect** → 选中节点 → 打开开关。首次会请求「添加 VPN 配置」，允许即可。

## 7. 验证（3 分钟）

| # | 在手机的 Safari 打开 | 期望 |
|---|---|---|
| 1 | <https://ipleak.net/> | IP = `residential.expectedExitIp`（住宅），DNS 为美国解析器 |
| 2 | <https://api.ipify.org> | IP = `vps.publicIp`（VPS 直出）——说明「全量经服务器」生效 |
| 3 | <https://ipv6.icanhazip.com> | 打不开 / 无结果；**显示中国运营商 IPv6 就是泄漏**，回第 5 节检查 Capture all traffic / Use IPv6 |
| 4 | 和电脑对比 | 电脑上专用浏览器预检/验收入口是同一个住宅 IP，两边一致 |
| 5 | 打开 Claude App / claude.ai | 正常登录使用；之后长期保持这个账号只在同一个住宅 IP 上出现 |

第 1 项能显示住宅 IP，说明服务端分流和住宅链路都正常；Claude 域名走的是同一批规则。

## 8. 防封 checklist（比配置更重要）

1. **不要裸奔登录 Claude**：蜂窝网络下运营商有公网 IPv6，VPN 没连上时可能直接连出去。
2. 手机上给 **Claude App 关掉「蜂窝数据」**（设置 → 蜂窝网络 → Claude），离开 Wi-Fi 就干脆用不了。
3. **Always on 打开**；平时不要手动关 VPN；关 VPN 时别打开 Claude。
4. 不要在手机上再挂别的机场/节点登录 Claude（同一账号多国 IP 是典型风控信号）。
5. Safari 登录时关掉 **iCloud 私人转发**（设置 → Apple ID → iCloud → 私人转发），它会改 Safari 出口 IP。
6. 时区 / 语言 / 账号资料保持与既有记录一致，不要为了「更像美国人」频繁改。
7. 这条住宅链路不要跑 BT/大流量下载（住宅服务商条款 + 滥用会连累 Claude）。

## 9. 「不走服务器就 reject」能做到什么程度

| 层 | 现状 | 说明 |
|---|---|---|
| 客户端路由 | 全量 | All via VPN 没有 DIRECT 规则；节点失败 = 连接失败，不回落直连 |
| 服务端 | fail-closed | UDP 全拦；住宅不可达时 Claude 直接失败；Claude IPv6 段 REJECT；私网/BT 拦截 |
| iOS 系统 | 有边界 | VPN 断开时系统会恢复直连；按需连接不是监管设备的 Always-On VPN |

想更硬：给手机分配固定 MAC/IP，家用路由器只允许它访问 `VPS_IP:443` 和 DNS，其余 DROP。
这样 VPN 一断，手机直接没网可用。个人设备不建议折腾 MDM 强制 Always-On。

**必须知道的边界**：VPN 被关掉/配置被删后，手机上任何 App 都会走本地网络，这是 iOS 机制，
任何第三方客户端都拦不住。防封靠习惯 + 上面第 8 节。

## 10. 换链接 / 吊销

默认情况下手机和电脑**共用 `vps.uuid`**：

- 换 UUID（两台设备都失效）：VPS 上 `xray uuid` → 改 `vps.uuid` → `Render-All.ps1` → 部署 → 重新生成二维码 → 两台设备重新导入；
- 只想停掉手机、不影响电脑：见第 11 节，给手机单独一个 UUID 后再删掉它。

## 11. 可选：给手机单独一个 UUID（可单独吊销）

默认一个 UUID 够用；如果你要「丢手机时只吊销手机」，在 `templates/xray.config.json.tpl` 的
443 入站 `clients` 里加第二个客户端，然后用它的 UUID 生成一份手机专用链接：

```json
{ "id": "手机专用-UUID", "flow": "xtls-rprx-vision", "email": "phone" }
```

重新 Render + 部署后，用这个 UUID 按同样格式拼 `vless://` 链接、生成二维码给手机。
要吊销就把这个 client 删掉，重新 Render + 部署；电脑不受影响。

> 如果你自己还配了 **Hysteria2** 入口，OneXray 也支持导入（链接是 `hysteria2://...`）。
> 本模板默认只生成 Xray（VLESS+REALITY）的二维码，不包含 Hysteria2 服务端配置。

## 12. 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| 连上但所有网页打不开 | 多半是 Smart Routing 默认「大陆直连」，或客户端不支持 REALITY 的 ML-KEM；按第 4 节改成 All via VPN，必要时换 OneXray |
| 只有国外站打不开、国内正常 | 流量没进 VPN：确认节点选中、连接真的建立（OneXray 首页有流量统计） |
| DNS 解析失败 | 恢复默认代理 DNS（`tcp://8.8.8.8`）；不要在本机 DNS 里填国内 DoH |
| 检测页显示中国运营商 IPv6 | 系统级泄漏：开 Capture all traffic、保持 Use IPv6 开启；确认没把当前 Wi-Fi 加进「断开 VPN」列表 |
| 切后台/进兜后 Claude 断 | iOS 回收 VPN 扩展；打开 Always on，或重新连一次 |
| Claude 提示地区不支持 / 验证循环 | 确认 VPN 已连、Claude 域名出口是住宅 IP（第 7 节第 1 项）；不要切直连重试 |
| 扫码没反应 | 用 OneXray 内置扫码，不要用系统相机里的网页识别；或直接粘贴 `xray-link.txt` |
| 没有 `xray-qr.png` | Render 的 WARNING 里看原因；`xray-link.txt` 仍可用。也可手动：`scripts\New-QrPng.ps1 -TextPath .\build\client\xray-link.txt -Path .\xray-qr.png` |
| 想确认手机是否真连到 VPS | VPS 上 `ss -tn state established '( sport = :443 )'` 能看到连接；或关 VPN 后 Claude 立刻不可用 |
