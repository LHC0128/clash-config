# ============================================================================
# 由 scripts/Render-All.ps1 从 templates/mihomo.yaml.tpl 生成
# 不要直接编辑 build/ 下的文件；改 config.local.json 后重新生成
#
# 入口：
#   {{NODE_NAME}}         VLESS + REALITY / TCP 443（默认）
#   Hysteria2 / UDP 443 + UDP 8443（config.local.json 里 hy2.enabled=true 时生成）
# 用 {{ENTRY_GROUP}} 组在 TCP 与 UDP 入口之间手动切换；Claude/AI 组都跟随 {{ENTRY_GROUP}}。
#
# 路由模式：{{ROUTING_MODE}}（config.local.json 的 routing.mode）
#   full  = 服务器端全量住宅（默认）：除本机/局域网/保留地址外，所有流量 → PROXY → ENTRY → VPS，
#           由服务端统一转给住宅代理，出口 IP 恒为静态住宅 IP。
#   split = 可选分流：Claude/AI 域名走住宅，国内站点直连，YouTube 与其余流量由 VPS 直出。
# 规则不在本文件里，由 profiles/Script.js 按模式注入（见该文件第 2 节）。
# ============================================================================
mixed-port: {{MIXED_PORT}}
allow-lan: false
mode: rule
log-level: info
ipv6: false
unified-delay: true
tcp-concurrent: true

profile:
  store-selected: true
  store-fake-ip: true

proxies:
  # ---------------- 入口 1：VLESS + REALITY（TCP） ----------------
  - name: "{{NODE_NAME}}"
    type: vless
    server: {{VPS_HOST}}
    port: {{VPS_PORT}}
    uuid: {{VPS_UUID}}
    network: tcp
    tls: true
    udp: true
    packet-encoding: xudp
    flow: xtls-rprx-vision
    servername: {{VPS_SNI}}
    client-fingerprint: chrome
    reality-opts:
      public-key: "{{REALITY_PUBKEY}}"
      short-id: "{{REALITY_SHORTID}}"
      support-x25519mlkem768: true
{{HY2_PROXY_BLOCK}}
proxy-groups:
  # 入口切换组：TCP（VLESS）与 UDP（Hysteria2）之间手动切换；成员全是服务器节点，无 DIRECT。
  - name: "{{ENTRY_GROUP}}"
    type: select
    proxies: [{{ENTRY_MEMBERS}}]

  # 最终出口组：只包含入口组（Claude / AI / 国内直连等规则由全局扩展脚本 Script.js 注入）
  - name: "{{PROXY_GROUP}}"
    type: select
    proxies: ["{{ENTRY_GROUP}}"]

rules:
  # 其余规则由 Script.js 注入
  - MATCH,{{PROXY_GROUP}}
