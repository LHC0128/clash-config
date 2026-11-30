# ============================================================================
# 由 scripts/Render-All.ps1 从 templates/mihomo.yaml.tpl 生成
# 不要直接编辑 build/ 下的文件；改 config.local.json 后重新生成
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

proxy-groups:
  # 最终出口组：只包含你的 VPS 节点。
  # Claude / AI / 直连等规则由全局扩展脚本 Script.js 注入。
  - name: "{{PROXY_GROUP}}"
    type: select
    proxies: ["{{NODE_NAME}}"]

rules:
  # 其余规则由 Script.js 注入
  - MATCH,{{PROXY_GROUP}}
