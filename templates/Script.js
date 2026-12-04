// =============================================================================
// Clash Verge Rev「全局扩展脚本 / Script」—— 客户端侧最终配置（2026-11-26）
//
// 放在「全局扩展脚本」里：订阅更新/切换 profile 都不会覆盖，且对所有 profile 生效。
//
// 路由模式（config.local.json 的 routing.mode，由 Render-All.ps1 注入；默认 split）：
//   split = 分流（默认）：Claude 系 → Claude 组（住宅），OpenAI/Gemini/Google 系 → AI 组（住宅），
//           国内站点直连，YouTube 与其余流量由 VPS 直出。
//   full  = 可选服务器端全量住宅：客户端只把本机/局域网/保留地址直连，其余全部交给 VPS；
//           服务端再把所有出站转给住宅代理 —— 出口 IP 恒为静态住宅 IP。
//
// 职责（按用户要求）：
//   1) 入口组 {{ENTRY_GROUP}}：手动在 TCP(VLESS) / UDP(Hysteria2) 之间切换；成员全是服务器节点、无 DIRECT
//   2) 策略组 Claude / AI：只引用 {{ENTRY_GROUP}}（无 DIRECT、无自动测速/故障转移）；full 模式下不参与选路
//   3) 规则：split → Claude/AI 域名分流 + 国内直连 + MATCH,PROXY；full → 仅本机/局域网直连，其余 MATCH,PROXY
//   4) DNS：fake-ip 由客户端接管；走代理的域名用 DoH 经代理组发出（split=Claude 组，full=PROXY 组）；
//      直连流量用国内 DoH（direct-nameserver）；局域网名交给系统 DNS
//   5) sniffer：嗅探 TLS/HTTP/QUIC 并用真实域名覆盖目标，交给服务端解析
//   6) 关闭客户端内核 IPv6（dns.ipv6 另设 false，只影响是否返回 AAAA）
//   7) 局域网/保留地址、Tailscale(100.64.0.0/10) 与 Tailscale 进程直连，不被 TUN 接管
//   8) 不在客户端拦截 UDP（UDP 交给节点；节点/服务端不支持时由服务端拒绝，绝不回落直连）
//   9) TUN 的 stack/auto-route/strict-route/dns-hijack 由本脚本写死；TUN 开关仍由界面控制
//  10) geo 数据库自动更新（168h），保证 GEOSITE/GEOIP 判定不因库过期而漂移
// =============================================================================

function main(config, profileName) {
  // #8（可选，默认关）：把 Claude 块里 3 条 DOMAIN-KEYWORD 收紧成精确 DOMAIN-SUFFIX。
  // false = 与参考配置逐条一致（当前）；true = 少误伤，但规则不再逐字等于参考。
  var TIGHTEN_MONITOR_KEYWORDS = false;
  // 路由模式：split = 分流（默认）；full = 可选服务器端全量住宅。由 Render-All.ps1 按 routing.mode 注入。
  var ROUTING_MODE = "{{ROUTING_MODE}}";
  var CLAUDE_GROUP = "{{CLAUDE_GROUP}}";
  var AI_GROUP = "{{AI_GROUP}}";
  var PROXY_GROUP = "{{PROXY_GROUP}}";
  // DNS 走哪一组解析：split 用 Claude 组，full 用 PROXY 组（两条路的出口都是住宅 IP）
  var DNS_GROUP = (ROUTING_MODE === "full") ? PROXY_GROUP : CLAUDE_GROUP;
  var NODE = "{{NODE_NAME}}";
  var ENTRY_GROUP = "{{ENTRY_GROUP}}";
  var ENTRY_MEMBERS = [{{ENTRY_MEMBERS}}];

  if (!config || typeof config !== "object") return config;

  // ---------------------------------------------------------------- 1) 策略组：入口组 + Claude / AI
  // {{ENTRY_GROUP}}：只含服务器节点（VLESS 与 Hysteria2）；无 DIRECT、不用 url-test/fallback
  var groups = Array.isArray(config["proxy-groups"]) ? config["proxy-groups"] : [];
  var kept = [];
  for (var i = 0; i < groups.length; i++) {
    var g = groups[i];
    if (g && (g.name === CLAUDE_GROUP || g.name === AI_GROUP || g.name === ENTRY_GROUP)) continue; // 幂等：去掉同名旧定义
    kept.push(g);
  }
  kept.unshift({
    name: ENTRY_GROUP,
    type: "select",
    proxies: ENTRY_MEMBERS
  });
  kept.unshift({
    name: CLAUDE_GROUP,
    type: "select",
    proxies: [ENTRY_GROUP]
  });
  // AI 组：ChatGPT / Gemini / Google 系，跟随入口组、与 Claude 组独立
  kept.push({
    name: AI_GROUP,
    type: "select",
    proxies: [ENTRY_GROUP]
  });
  config["proxy-groups"] = kept;

  // ---------------------------------------------------------------- 2) 规则置顶
  // 两套规则按 routing.mode 二选一，末尾都接 profile 里的 MATCH,<PROXY>（见下面的 matches 处理）。
  //   FULL_RULES  = 全量：只留「必须直连」的本机/局域网/保留地址，其余全部进 VPS → 住宅
  //   SPLIT_RULES = 分流：Claude / AI / 国内直连 三块规则，其余进 VPS（服务端按域名决定住宅还是直出）
  var FULL_RULES = [
    // Anthropic 的 IPv6 段直接拒绝，让 Claude 改走 IPv4（服务端也会拒绝这一段，这里省一次往返）
    "IP-CIDR6,2607:6bc0::/32,REJECT,no-resolve",
    // 本机 / 局域网 / 保留地址：直连且不触发本地解析（住宅代理也到不了这些地址）
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
    "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
    "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve",   // CGNAT / Tailscale
    "IP-CIDR6,fe80::/10,DIRECT,no-resolve",
    // Tailscale 进程直连（本机未安装时无副作用）
    "PROCESS-NAME,tailscaled.exe,DIRECT",
    "PROCESS-NAME,tailscale.exe,DIRECT",
    "GEOSITE,private,DIRECT"
  ];

  var SPLIT_RULES = [
    // ================================================================
    // 0) 用户指定的 Claude 规则块：放在所有规则最前面，顺序保持不变
    // ================================================================
    // Anthropic 的 IPv6 段直接拒绝，让 Claude 改走 IPv4（去向 REJECT，不是策略组）
    "IP-CIDR6,2607:6bc0::/32,REJECT,no-resolve",
    // 核心域名
    "DOMAIN-SUFFIX,anthropic.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,claude.ai," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,claude.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,clau.de," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,claudemcpclient.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,claudemcpcontent.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,claudeusercontent.com," + CLAUDE_GROUP,
    // CDN 与基础设施
    "DOMAIN,anthropic.com.cdn.cloudflare.net," + CLAUDE_GROUP,
    "DOMAIN,servd-anthropic-website.b-cdn.net," + CLAUDE_GROUP,
    // 认证与内容服务
    "DOMAIN,anthropic.auth0.com," + CLAUDE_GROUP,
    "DOMAIN,anthropic-com.ghost.io," + CLAUDE_GROUP,
    "DOMAIN,challenges.cloudflare.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,hcaptcha.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,withpersona.com," + CLAUDE_GROUP,
    // 监控与数据上报
    "DOMAIN-SUFFIX,sentry.io," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,statsigapi.net," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,segment.io," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,growthbook.io," + CLAUDE_GROUP,
    "DOMAIN,browser-intake-us5-datadoghq.com," + CLAUDE_GROUP,
    "DOMAIN-KEYWORD,datadog," + CLAUDE_GROUP,
    "DOMAIN-KEYWORD,sentry," + CLAUDE_GROUP,
    "DOMAIN-KEYWORD,sift," + CLAUDE_GROUP,
    // 支付
    "DOMAIN-SUFFIX,stripe.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,stripe.network," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,stripecdn.com," + CLAUDE_GROUP,
    // 客服与第三方组件
    "DOMAIN-SUFFIX,intercom.io," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,intercomcdn.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,usefathom.com," + CLAUDE_GROUP,
    // 域名分类（需要客户端已加载 geosite 数据库，已确认可用）
    "GEOSITE,anthropic," + CLAUDE_GROUP,
    "GEOSITE,category-ntp," + CLAUDE_GROUP,
    // 检测页（用于验证分流）
    "DOMAIN-SUFFIX,claude403.com," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,ipleak.net," + CLAUDE_GROUP,
    "DOMAIN-SUFFIX,browserleaks.com," + CLAUDE_GROUP,
    "DOMAIN,stun.l.google.com," + CLAUDE_GROUP,
    "DOMAIN,stun.cloudflare.com," + CLAUDE_GROUP,
    // IP 段 / ASN 兜底（ASN.mmdb 已确认 399358 = Anthropic, PBC）
    "IP-CIDR,160.79.104.0/21," + CLAUDE_GROUP + ",no-resolve",
    "IP-ASN,399358," + CLAUDE_GROUP + ",no-resolve",
    // 进程兜底：Claude 应用和 Claude Code 发出的、上面没匹配到的连接
    "PROCESS-PATH-REGEX,(?i).*/Claude[.]app/Contents/.*," + CLAUDE_GROUP,
    "PROCESS-NAME-REGEX,(?i)^claude([.]exe)?$," + CLAUDE_GROUP,
    "PROCESS-NAME-REGEX,(?i)^claude helper(.*)?$," + CLAUDE_GROUP,
    "PROCESS-PATH-REGEX,.*/[.]local/share/claude/versions/.*," + CLAUDE_GROUP,

    // ================================================================
    // 0b) ChatGPT / Gemini / Google 系 → 策略组 AI（服务端判定走住宅）
    //     - 与 Claude 同法：先用显式域名把关键面钉死，再用 GEOSITE 兜底，
    //       最后加进程兜底；库换版本/裁剪条目不改变这些域名的去向
    //     - Google 搜索/账号/静态资源一并走住宅，保证登录会话出口一致
    //     - YouTube / googlevideo 由服务端例外走 VPS 直出，避免视频消耗住宅流量
    //     - 不做 IP/ASN 兜底：Google AS15169 含 YouTube 段、OpenAI 在 Cloudflare
    //       共用段（AS13335），按 IP/ASN 会把视频与无关流量一起拽进住宅
    //     - Claude 策略组与其规则完全不动
    // ================================================================
    // --- Antigravity（Google 反重力 IDE）---
    "DOMAIN-SUFFIX,antigravity.google," + AI_GROUP,
    "DOMAIN,antigravity-pa.googleapis.com," + AI_GROUP,
    "DOMAIN,antigravity.googleapis.com," + AI_GROUP,
    "DOMAIN,antigravity-unleash.goog," + AI_GROUP,
    // --- Gemini / Code Assist 后端 ---
    "DOMAIN,cloudcode-pa.googleapis.com," + AI_GROUP,
    "DOMAIN,daily-cloudcode-pa.googleapis.com," + AI_GROUP,
    "DOMAIN,cloudaicompanion.googleapis.com," + AI_GROUP,
    "DOMAIN-SUFFIX,generativelanguage.googleapis.com," + AI_GROUP,
    "DOMAIN-SUFFIX,gemini.google.com," + AI_GROUP,
    "DOMAIN-SUFFIX,gemini.gstatic.com," + AI_GROUP,
    "DOMAIN,aistudio.google.com," + AI_GROUP,
    "DOMAIN,ai.studio," + AI_GROUP,
    "DOMAIN-SUFFIX,labs.google," + AI_GROUP,
    "DOMAIN-SUFFIX,notebooklm.google.com," + AI_GROUP,
    "DOMAIN-SUFFIX,jules.google.com," + AI_GROUP,
    "DOMAIN-SUFFIX,deepmind.google," + AI_GROUP,
    "DOMAIN-SUFFIX,makersuite.google.com," + AI_GROUP,
    "DOMAIN,alkalicore-pa.clients6.google.com," + AI_GROUP,
    "DOMAIN,alkalimakersuite-pa.clients6.google.com," + AI_GROUP,
    "DOMAIN,geminiweb-pa.clients6.google.com," + AI_GROUP,
    "DOMAIN,appsgenaiserver-pa.clients6.google.com," + AI_GROUP,
    "DOMAIN,appsgenaiserver-pa.googleapis.com," + AI_GROUP,
    "DOMAIN-SUFFIX,geller-pa.googleapis.com," + AI_GROUP,
    "DOMAIN,proactivebackend-pa.googleapis.com," + AI_GROUP,
    "DOMAIN,robinfrontend-pa.googleapis.com," + AI_GROUP,
    // --- OpenAI / ChatGPT ---
    "DOMAIN-SUFFIX,openai.com," + AI_GROUP,
    "DOMAIN-SUFFIX,chatgpt.com," + AI_GROUP,
    "DOMAIN-SUFFIX,chat.com," + AI_GROUP,
    "DOMAIN-SUFFIX,oaistatic.com," + AI_GROUP,
    "DOMAIN-SUFFIX,oaiusercontent.com," + AI_GROUP,
    "DOMAIN-SUFFIX,sora.com," + AI_GROUP,
    // --- 分类库兜底（显式列表未覆盖的 Google/OpenAI 域名）---
    "GEOSITE,openai," + AI_GROUP,
    "GEOSITE,google-gemini," + AI_GROUP,
    "GEOSITE,google," + AI_GROUP,
    // --- 进程兜底（应用只连 IP / 无 SNI 时）---
    "PROCESS-NAME-REGEX,(?i)^antigravity([.]exe)?$," + AI_GROUP,
    "PROCESS-NAME-REGEX,(?i)^antigravity helper(.*)?$," + AI_GROUP,
    "PROCESS-NAME-REGEX,(?i)^chatgpt([.]exe)?$," + AI_GROUP,
    "PROCESS-NAME-REGEX,(?i)^chatgpt helper(.*)?$," + AI_GROUP,

    // 2.2 常用国内应用：直连（含 UDP 不经节点），放在 Claude 规则之后、其他规则之前
    // 说明（#7）：微信/腾讯/字节/B站/知网/Springer/IEEE 等 57 条 DOMAIN-SUFFIX 已删除，
    //   它们全部被 2.5 的 GEOSITE,cn（110177 条后缀）完整覆盖，判定结果不变；
    //   这里只保留 GEOSITE,cn 覆盖不到、或"必须按域名而非 IP 判定"的条目。
    // 微信（WeChat 4.x：Weixin 主进程 + WeChatAppEx 小程序/内置浏览器）
    "PROCESS-NAME,Weixin.exe,DIRECT",
    "PROCESS-NAME,WeChatAppEx.exe,DIRECT",
    "PROCESS-NAME,WeChat.exe,DIRECT",
    // 汽水音乐（Soda Music，ByteDance）：进程直连；snssdk.com 不在 geosite:cn
    "PROCESS-NAME,SodaMusic.exe,DIRECT",
    "DOMAIN-SUFFIX,snssdk.com,DIRECT",
    // DeepSeek：deepseek.ai 不在 geosite:cn（deepseek.com/cn 已由 GEOSITE,cn 覆盖）
    "DOMAIN-SUFFIX,deepseek.ai,DIRECT",
    // 学术期刊/数据库：以下域名的 IP 常在境外，必须按域名直连才能用校内 IP 版权访问
    //   （sciencedirect/springer/nature/ieee 等在 geosite:cn 里，已删除；这些不在）
    "DOMAIN-SUFFIX,elsevier.com,DIRECT",
    "DOMAIN-SUFFIX,science.org,DIRECT",
    "DOMAIN-SUFFIX,sciencemag.org,DIRECT",
    "DOMAIN-SUFFIX,webofscience.com,DIRECT",
    "DOMAIN-SUFFIX,cell.com,DIRECT",
    "DOMAIN-SUFFIX,nejm.org,DIRECT",
    "DOMAIN-SUFFIX,thelancet.com,DIRECT",
    "DOMAIN-SUFFIX,arxiv.org,DIRECT",
    "DOMAIN-SUFFIX,medrxiv.org,DIRECT",
    "DOMAIN-SUFFIX,biorxiv.org,DIRECT",
    "DOMAIN-SUFFIX,ssrn.com,DIRECT",
    // Steam：只让「下载 CDN」直连；商店/社区网页不在此列，继续走默认代理
    "DOMAIN-SUFFIX,steamcontent.com,DIRECT",
    "DOMAIN-SUFFIX,steamcdn-a.akamaihd.net,DIRECT",
    "DOMAIN-SUFFIX,steamusercontent.com,DIRECT",
    "DOMAIN-SUFFIX,steamstatic.com,DIRECT",
    // UU 远程（网易 GameViewer）：远控/P2P 走直连，低延迟
    "PROCESS-NAME,GameViewer.exe,DIRECT",
    "PROCESS-NAME,GameViewerHealthd.exe,DIRECT",
    "PROCESS-NAME,GameViewerServer.exe,DIRECT",
    "PROCESS-NAME,GameViewerService.exe,DIRECT",
    "PROCESS-NAME,GameViewerLauncher.exe,DIRECT",

    // 2.3 本机 / 局域网 / 保留地址：直连且不触发本地解析
    "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
    "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve",
    "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
    "IP-CIDR,100.64.0.0/10,DIRECT,no-resolve",   // CGNAT / Tailscale
    "IP-CIDR6,fe80::/10,DIRECT,no-resolve",

    // 2.4 Tailscale 进程直连（本机未安装时无副作用）
    "PROCESS-NAME,tailscaled.exe,DIRECT",
    "PROCESS-NAME,tailscale.exe,DIRECT",

    // 2.5 国内站点直连（按规则判定直连，DNS 走 direct-nameserver）
    "GEOSITE,cn,DIRECT",
    "GEOSITE,private,DIRECT",
    "GEOIP,CN,DIRECT"
  ];

  // routing.mode = split（默认，分流）→ SPLIT_RULES；full（可选，服务器端全量住宅）→ FULL_RULES
  var prepend = (ROUTING_MODE === "full") ? FULL_RULES : SPLIT_RULES;

  if (TIGHTEN_MONITOR_KEYWORDS) {
    var kwFrom = [
      "DOMAIN-KEYWORD,datadog," + CLAUDE_GROUP,
      "DOMAIN-KEYWORD,sentry," + CLAUDE_GROUP,
      "DOMAIN-KEYWORD,sift," + CLAUDE_GROUP
    ];
    var kwTo = [
      ["DOMAIN-SUFFIX,datadoghq.com," + CLAUDE_GROUP, "DOMAIN-SUFFIX,datadog.com," + CLAUDE_GROUP],
      ["DOMAIN-SUFFIX,getsentry.com," + CLAUDE_GROUP],
      ["DOMAIN-SUFFIX,siftscience.com," + CLAUDE_GROUP]
    ];
    var tightened = [];
    for (var t = 0; t < prepend.length; t++) {
      var idx = kwFrom.indexOf(prepend[t]);
      if (idx >= 0) {
        for (var u = 0; u < kwTo[idx].length; u++) tightened.push(kwTo[idx][u]);
      } else {
        tightened.push(prepend[t]);
      }
    }
    prepend = tightened;
  }

  var rules = Array.isArray(config.rules) ? config.rules : [];
  var body = [];
  var matches = [];
  for (var j = 0; j < rules.length; j++) {
    var r = rules[j];
    if (typeof r !== "string") { body.push(r); continue; }
    if (prepend.indexOf(r) >= 0) continue;          // 去重
    if (r.toUpperCase() === "NETWORK,UDP,REJECT") continue; // 不再在客户端拦 UDP
    if (/^MATCH\b/i.test(r)) { matches.push(r); continue; }
    body.push(r);
  }
  if (matches.length === 0) matches.push("MATCH,PROXY");
  config.rules = prepend.concat(body).concat(matches);

  // ---------------------------------------------------------------- 3) DNS
  config.dns = {
    enable: true,
    ipv6: false,
    "enhanced-mode": "fake-ip",
    "fake-ip-range": "198.18.0.1/16",
    // 与参考配置逐字一致：仅 3 条（2026-11-26 从 7 条恢复）
    "fake-ip-filter": ["+.lan", "+.local", "geosite:private"],
    // 只用于解析 DoH 服务器自身域名
    "default-nameserver": ["223.5.5.5", "119.29.29.29"],
    // 节点地址是域名时才需要（当前 {{NODE_NAME}} 是 IP，保留兜底）
    "proxy-server-nameserver": ["https://223.5.5.5/dns-query"],
    // 默认（走代理的域名）：经代理侧解析；split 走 Claude 组、full 走 PROXY 组，出口都是住宅 IP
    nameserver: [
      "https://1.1.1.1/dns-query#" + DNS_GROUP,
      "https://8.8.8.8/dns-query#" + DNS_GROUP
    ],
    // 按规则判定直连的连接：国内 DoH
    "direct-nameserver": [
      "https://223.5.5.5/dns-query",
      "https://doh.pub/dns-query"
    ],
    // 局域网名字交给系统（路由器）DNS
    "nameserver-policy": {
      "+.lan,+.local": "system"
    }
  };

  // ---------------------------------------------------------------- 4) 嗅探
  config.sniffer = {
    enable: true,
    "force-dns-mapping": true,
    "parse-pure-ip": true,
    "override-destination": true,
    sniff: {
      TLS: { ports: [443, 8443] },
      HTTP: { ports: [80, "8080-8880"] },
      QUIC: { ports: [443] }
    }
  };

  // ---------------------------------------------------------------- 6) TUN 关键字段（#10）
  // 只写"策略性"字段，不写 enable：开关仍然只由客户端界面的 TUN 开关决定，
  // 避免脚本把 TUN 强行打开而导致界面开关失效。
  var tun = (config.tun && typeof config.tun === "object") ? config.tun : {};
  tun.stack = "mixed";
  tun["auto-route"] = true;
  tun["strict-route"] = false;
  tun["auto-detect-interface"] = true;
  tun["dns-hijack"] = ["any:53"];
  config.tun = tun;

  // ---------------------------------------------------------------- 5) 内核 IPv6 / 进程匹配
  config.ipv6 = false;
  // 与参考配置逐字一致：always（2026-11-26 从 strict 恢复）
  config["find-process-mode"] = "always";

  // ---------------------------------------------------------------- 7) geo 数据自动更新（#12）
  // 规则依赖 GEOSITE,cn / GEOSITE,anthropic / GEOIP,CN，库过期会改变分流结果。
  // interval 单位小时；下载失败只记日志，不影响启动。
  config["geo-auto-update"] = true;
  config["geo-update-interval"] = 168;

  return config;
}
