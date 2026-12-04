# 排障

> 先跑 scripts/Test-Config.ps1 和 windows/verify-new-machine.ps1，按输出定位。
> 不要用“重装”当第一步；先确认是配置、网络、还是本机策略问题。

## SSH 与初始化

| 症状 | 可能原因 | 处理 |
|---|---|---|
| Add-SshKey.ps1 退出码 2 | 公钥还没装到 VPS | 按脚本打印的 A / B / C 命令之一执行，然后重跑（不带 -SshPassword） |
| Posh-SSH 安装失败 | 没有 NuGet / 网络受限 | 忽略：改用弹窗输一次密码，或走「VPS 面板网页终端」手动加公钥 |
| `Permission denied (publickey)` | 公钥没写进 authorized_keys / 用户名不对 | 网页终端里 `cat ~/.ssh/authorized_keys` 确认；`chmod 700 ~/.ssh`、`chmod 600 ~/.ssh/authorized_keys` |
| `Connection timed out` | 22 没放行 / IP 换了 | 服务商面板安全组放行 22；确认 IP |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | 重装过系统 / 换过 IP | `ssh-keygen -R <IP>`，再重跑 Add-SshKey.ps1 |
| Init-Config：VPS 上没有 xray | 没装 Xray | 加 `-InstallXray`（官方脚本），或按 [vps.md](vps.md) 第 1 步装 |
| Init-Config：静态住宅代理连不上 | 账密/端口错；白名单没加 VPS IP；住宅不支持 SOCKS5 | 在 VPS 上手动 `curl --proxy socks5h://HOST:PORT --proxy-user u:p https://api.ipify.org`；白名单加 **VPS 公网 IP**；只有 HTTP 就 `-ResProtocol http` |
| Init-Config：REALITY 密钥为空 | `xray x25519` 输出格式变了 | 把 `xray x25519` 和 `vps/bootstrap.sh` 的输出发出来 |
| deploy.sh：配置测试失败 | 模板渲染错 / 字段为空 | 重跑 Render-All；看 xray 打印的错误；线上配置不会动 |
| deploy.sh：启动失败并自动回滚 | 443 被占 / 端口没放行 / 配置错 | `journalctl -u xray -n 30`；释放端口后重试 |

## 客户端

| 症状 | 可能原因 | 处理 |
|---|---|---|
| 找不到 clash-verge.exe | 没装 Verge / 装在非标准路径 | 装 Clash Verge Rev 2.5.10+；或 -VergeExe 传路径 |
| TUN 网卡 Meta 不出现 | 服务模式没装 / 没允许 UAC | Verge 设置里点「安装服务」，允许；再打开 TUN |
| 所有网站打不开 | 节点连不上 / VPS 443 不通 | 先 ssh 到 VPS，systemctl status xray；从 VPS 本机 curl 测试 |
| REALITY authentication failed | 客户端缺 MLKEM / 公钥或 shortId 不对 | 用 Verge 2.5.10+ 自带内核；核对 xray x25519 的 Public key 与 shortId |
| Claude 出口是 VPS IP | 服务端没命中 Claude 路由 / 住宅挂了 | 看 journalctl -u xray；确认 residential outbound 和路由顺序 |
| 普通流量出口不符合预期 | `routing.mode` 与实际部署不一致 / 本机规则直连 / TUN 没接管 | split（默认）普通出口应为 VPS IP，full 应为**住宅 IP**；先看 `build/summary.txt` 的 Routing 行，再确认 profile 选中、TUN 开、系统代理关、VPS 已部署同一份配置 |
| 国内站点变慢或打不开（full 模式） | 全量住宅：国内流量也绕到住宅出口 | 这是全量模式的代价；要国内直连就改回 `routing.mode=split`，重新 Render + 部署 VPS + 重装客户端 |
| 只有浏览器能上网 | 没开 TUN | 开 TUN；或检查其它程序是否被防火墙单独拦截 |
| 物理网卡 DNS 不是 198.18.0.2 | DNS Shield 任务没跑 / TUN 未 Up | 手动跑 windows/scripts/tun-dns-shield.ps1 -Action Apply；等 1 分钟 |
| kill-switch 显示 SKIP | 没装 Claude 桌面版 / 原生 Claude Code | 正常；装好后跑 claude-killswitch.ps1 -Action Apply |
| kill-switch 显示 DRIFT | 网卡名变了 / Appx 路径变了 | 以当前用户跑 claude-killswitch.ps1 -Action Apply；不要用 SYSTEM |
| 浏览器弹 missing: Start-ClaudeBrowser.ps1 | .vbs 与 .ps1 不同目录 | 整个 browser 文件夹一起搬 |
| 浏览器双击无窗口 | 预检失败（端口/出口/浏览器） | 看 %LOCALAPPDATA%/ClashTools/DedicatedBrowser/logs/launcher.log |
| 浏览器一启动就被杀 | Edge 主进程绕代理直连 | 改用 ego lite 或 Chrome；不要用 Edge 严格模式 |
| 隧道模式 1081 端口没起来 | SSH 别名不通 / VPS 1080 没监听 | ssh 别名测试；VPS 上 ss -lntp 查 1080 |
| .ps1 中文乱码/解析错误 | 保存成无 BOM UTF-8 | 用 UTF-8 带 BOM 保存；.vbs 纯 ASCII + CRLF |

## VPS

| 症状 | 可能原因 | 处理 |
|---|---|---|
| xray run -test 失败 | JSON 语法 / 占位符没替换 / 权限 | 重新 Render；确认没有 REPLACE 或 {{...}}；chown root:xray |
| systemctl start 失败 | 端口被占用 / 配置路径错 | journalctl -u xray -n 100；ss -lntp 看 443 |
| 443 不通 | 防火墙/安全组 | ufw status；云厂商安全组放行 443 |
| 1080 不在 127.0.0.1 | 模板被改 / 监听地址错 | 检查 socks-local inbound 的 listen |
| 住宅出口不对 | 账密/白名单/host/port | 在 VPS 上用 curl --socks5-hostname 127.0.0.1:1080 测试 |
| Claude 走到 VPS IP | 路由顺序 / domainStrategy / 住宅出站不可用 | 确认 residential outbound 在 direct 之前，Claude 规则命中；full 模式下 Claude 由最后一条兜底规则强制走住宅，出现 VPS IP 说明 residential 出站坏了或被手改 |
| 访客 8443 不通 | ufw / guest.enabled=false | 放行 8443；重新 Render 并替换配置 |
| 改了配置没生效 | chattr +i 只读锁 | chattr -i，替换，重启，chattr +i |

## OneXray / 手机扫码

| 症状 | 可能原因 | 处理 |
|---|---|---|
| 没生成 `ipad-qr.png` | 二维码渲染失败（缺 System.Drawing / 非 Windows） | 看 Render 的 WARNING；`ipad-link.txt` 仍可用，粘贴导入即可；或手动 `scripts\New-QrPng.ps1 -TextPath .\build\client\ipad-link.txt -Path .\ipad-qr.png` |
| Render 报 `ipad.uuid 为空` / `不是合法 UUID` | `ipad.enabled=true` 但 UUID 没填 | VPS 上 `xray uuid` 填进 `ipad.uuid`，或重跑 `Init-Config.ps1` |
| Render 报 `ipad.uuid 不能和 vps.uuid 相同` | iPad 复用了电脑的 UUID | 生成独立 UUID（这样能单独吊销） |
| 扫码后连上但所有网页打不开 | OneXray 默认 Smart Routing 把大陆站点直连，或客户端不支持 REALITY ML-KEM | 路由改 **All traffic through VPN**；老客户端换 OneXray |
| `ipleak.net` 不是住宅 IP | 服务端没部署新配置 / 分流未命中 | 先确认 443 已部署、节点能通；VPS 上从 1080 探测住宅出口 |
| `api.ipify.org` 的 IP 不对 | 流量没全量进 VPN / 服务端没走住宅 | split（默认）应为 VPS IP，full 应为**住宅 IP**；检查 OneXray 路由模式、节点是否选中、VPS 是否部署了同一份配置 |
| 检测页显示中国运营商 IPv6 | 系统级泄漏 | VPN Tunnel 里开 **Capture all traffic**、保持 **Use IPv6**；别把当前 Wi-Fi 加进「断开 VPN」列表 |
| 换 UUID 后旧二维码还能连 | 只改了 config，没重新部署 | 重新 Render → `vps/deploy.sh`；旧 UUID 从 443 入站消失后才真正失效 |

## 浏览器

| 症状 | 处理 |
|---|---|
| 预检出口不是 expectedExitIp | 检查 ProbeUrl 是否从期望出口返回；住宅/VPS 分流是否正确 |
| Clash 模式预检失败 | Clash 在跑？7897 可连？profile 是生成的 local profile？ |
| 隧道模式预检失败 | ssh 别名可登录？1081 被占用？ssh -L 参数是否正确？ |
| 时区/语言不对 | 改 config.local.json 的 browser.timezone/locale，重新 Render + 安装 |
| 想换目标站 | 同时改 browser.targetUrl 和 probeUrl；probe 必须从期望出口返回 IP |

## 安全

- 排障日志里不要贴 UUID、私钥、住宅账密、完整 authorized_keys。
- 不要把 config.local.json 或 build/ 发给别人。
- 需要远程协助时，先脱敏，只发错误行和脱敏后的配置摘要。
