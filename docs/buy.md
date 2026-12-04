# 买 VPS 和静态住宅 IP（含我的邀请码）

> 这个项目只需要两样东西：一台 **VPS** + 一个 **静态住宅 IP**。
> 下面两个链接是**我的邀请 / 分享链接**，通过它们下单**不会比原价贵**，我会拿到一点返佣，用来继续维护这个项目。
> 不想用链接也完全没问题：直接去官网按原价买，后面的教程和脚本一模一样。

| 要买什么 | 链接 | 邀请码 |
|---|---|---|
| VPS（跑 Xray） | <https://my.racknerd.com/aff.php?aff=22764> | `aff=22764` |
| 静态住宅 IP（给 Claude/AI 用） | <https://share.cliproxy.com/share/5qkahbobx> | `5qkahbobx` |

---

## 1. VPS（RackNerd）

打开上面的链接，选一个 **KVM VPS** 的年付套餐就够用：

| 项 | 建议 |
|---|---|
| 配置 | 1 vCPU / 1 GB 内存 / 20 GB+ SSD 起步；只跑 Xray，不需要更高 |
| 机房 | **Los Angeles（美西）**优先，其次 San Jose / Seattle / Dallas |
| 系统 | **Ubuntu 24.04 LTS 64bit**（Debian 12 也行） |
| 流量 | 套餐自带 1–3 TB/月，够用 |
| IP | 必须带 **1 个独立 IPv4**；不要买 NAT / 共享 IP 的便宜货，本项目不支持纯 IPv6 |
| 价格 | 以官网当期为准，这类年付套餐通常在 $10–30/年 |

> RackNerd 的促销套餐名字经常换，认准 **KVM VPS + 独立 IPv4 + SolusVM 面板**即可。

下单后几分钟会收到开通邮件（邮件标题一般是 *KVM VPS Login Information*），里面有：

- **IP 地址** → 本项目的 `vps.host`
- **root 密码** → 本项目的 SSH 密码
- **SSH 端口** → 一般是 `22`

拿到后先确认能连上（Windows 自带 PowerShell 就能跑）：

```powershell
Test-NetConnection <VPS_IP> -Port 22
```

### 拿到 VPS 后还要做两件小事

1. 服务商面板 / 云防火墙里放行 **22/tcp** 和 **443/tcp**；以后要用访客入口再放行 **8443/tcp**。
2. 如果买的静态住宅 IP 服务商是 **IP 白名单**模式，把 **VPS 的公网 IP** 加进白名单（不是你家电脑的 IP）。

不用装面板、不用跑一键脚本、不用改 SSH 端口。

---

## 2. 静态住宅 IP（CliProxy）

Claude 稳不稳，主要看这个出口 IP 干不干净。要买 **静态住宅 / ISP 代理**，不要买机房代理，也不要买动态轮换：

- 打开上面的分享链接，按它的套餐买 **1 个静态住宅 IP（SOCKS5）**，一般按月付；
- 城市 / 国家要跟你 Claude 账号资料一致（不一致比机房 IP 更容易被风控）；
- 住宅代理只用于合规用途，遵守服务商条款。

买完在面板里能找到这几个值（不同面板叫法略有差别）：

| 面板里的叫法 | 本项目字段 | 说明 |
|---|---|---|
| Proxy Host / Gateway / 代理地址 | `residential.host` | 一般是域名，也可能是 IP |
| Port | `residential.port` | 常见 8000 / 1080 / 3128 |
| Username / 用户名 | `residential.username` | 账密模式才有 |
| Password / 密码 | `residential.password` | 账密模式才有 |
| 出口 IP（Exit IP） | `residential.expectedExitIp` | 脚本会自动探测；测不到再手填 |

两个容易踩的坑：

- **IP 白名单模式**（面板里没有账密）：把 **VPS 的公网 IP** 加白名单，然后初始化时 `-ResUser ""`。
- **账密模式**：确认协议是 SOCKS5；如果只有 HTTP，初始化时加 `-ResProtocol http`。

---

## 3. 买完只要告诉我这些

```text
VPS：       IP / SSH 端口（默认 22）/ 用户名（默认 root）/ 密码
静态 IP：   host / port / 用户名 / 密码
```

密码的处理方式二选一（见 [AGENTS.md](../AGENTS.md) 第 2 节）：

- **A. 把密码给 agent**：agent 用它登录一次、装好公钥，之后只用密钥；密码不写进任何文件。
- **B. 不给密码**：agent 生成密钥后给你一条命令，你粘到 VPS 服务商面板的「网页终端 / VNC」里执行一次。

其余参数（UUID、REALITY 密钥、SNI、端口、时区、浏览器……）都有默认值，脚本会自己生成 / 探测，**不用你回答**。
