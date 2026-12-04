{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "vless-reality-443",
      "listen": "0.0.0.0",
      "port": {{VPS_PORT}},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "{{VPS_UUID}}",
            "flow": "xtls-rprx-vision"
          },
          {
            "id": "{{IPAD_UUID}}",
            "flow": "xtls-rprx-vision",
            "email": "{{IPAD_EMAIL}}"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "{{VPS_SNI}}:443",
          "xver": 0,
          "serverNames": [
            "{{VPS_SNI}}"
          ],
          "privateKey": "{{REALITY_PRIVATE_KEY}}",
          "shortIds": [
            "{{REALITY_SHORTID}}"
          ],
          "minClientVer": "1.8.2"
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ],
        "routeOnly": false
      }
    },
    {
      "tag": "socks-local",
      "listen": "127.0.0.1",
      "port": {{SOCKS_PORT}},
      "protocol": "socks",
      "settings": {
        "auth": "noauth",
        "udp": false
      }
    },
    {
      "tag": "hy2-bridge",
      "listen": "127.0.0.1",
      "port": {{HY2_BRIDGE_PORT}},
      "protocol": "socks",
      "settings": {
        "auth": "noauth",
        "udp": false
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls"
        ],
        "routeOnly": false
      }
    },
    {
      "tag": "guest-8443",
      "listen": "0.0.0.0",
      "port": {{GUEST_PORT}},
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "{{GUEST_UUID}}",
            "flow": "xtls-rprx-vision",
            "email": "guest1"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "dest": "{{VPS_SNI}}:443",
          "xver": 0,
          "serverNames": [
            "{{VPS_SNI}}"
          ],
          "privateKey": "{{REALITY_PRIVATE_KEY}}",
          "shortIds": [
            "{{REALITY_SHORTID}}"
          ]
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ],
        "routeOnly": true
      }
    }
  ],
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom"
    },
    {
      "tag": "residential",
      "protocol": "socks",
      "settings": {
        "servers": [
          {
            "address": "{{RES_HOST}}",
            "port": {{RES_PORT}},
            "users": [
              {
                "user": "{{RES_USER}}",
                "pass": "{{RES_PASS}}"
              }
            ]
          }
        ]
      }
    },
    {
      "tag": "blocked",
      "protocol": "blackhole"
    }
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "type": "field",
        "protocol": [
          "bittorrent"
        ],
        "outboundTag": "blocked"
      },
      {
        "type": "field",
        "ip": [
          "geoip:private"
        ],
        "outboundTag": "blocked"
      },
      {
        "type": "field",
        "network": "udp",
        "outboundTag": "blocked"
      },
      {
        "type": "field",
        "ip": [
          "2607:6bc0::/32"
        ],
        "outboundTag": "blocked"
      },
      {
        "type": "field",
        "inboundTag": [
          "socks-local"
        ],
        "outboundTag": "residential"
      },
      {
        "type": "field",
        "inboundTag": [
          "guest-8443"
        ],
        "outboundTag": "direct"
      },
      {
        "type": "field",
        "domain": [
          "geosite:youtube",
          "domain:googlevideo.com",
          "domain:ytimg.com",
          "domain:yt3.ggpht.com",
          "domain:ggpht.com"
        ],
        "outboundTag": "{{YT_OUTBOUND}}"
      },
      {
        "type": "field",
        "domain": [
          "domain:anthropic.com",
          "domain:claude.ai",
          "domain:claude.com",
          "domain:clau.de",
          "domain:claudemcpclient.com",
          "domain:claudemcpcontent.com",
          "domain:claudeusercontent.com",
          "full:anthropic.com.cdn.cloudflare.net",
          "full:servd-anthropic-website.b-cdn.net",
          "full:anthropic.auth0.com",
          "full:anthropic-com.ghost.io",
          "full:challenges.cloudflare.com",
          "domain:cloudflareinsights.com",
          "domain:hcaptcha.com",
          "domain:withpersona.com",
          "domain:sentry.io",
          "domain:statsigapi.net",
          "domain:segment.io",
          "domain:growthbook.io",
          "full:browser-intake-us5-datadoghq.com",
          "keyword:datadog",
          "keyword:sentry",
          "keyword:sift",
          "domain:stripe.com",
          "domain:stripe.network",
          "domain:stripecdn.com",
          "domain:intercom.io",
          "domain:intercomcdn.com",
          "domain:usefathom.com",
          "geosite:anthropic",
          "geosite:category-ntp",
          "domain:claude403.com",
          "domain:ipleak.net",
          "domain:browserleaks.com",
          "full:stun.l.google.com",
          "full:stun.cloudflare.com",
          "domain:antigravity.google",
          "full:antigravity-pa.googleapis.com",
          "full:antigravity.googleapis.com",
          "full:antigravity-unleash.goog",
          "full:cloudcode-pa.googleapis.com",
          "full:daily-cloudcode-pa.googleapis.com",
          "full:cloudaicompanion.googleapis.com",
          "domain:generativelanguage.googleapis.com",
          "domain:gemini.google.com",
          "domain:gemini.gstatic.com",
          "full:aistudio.google.com",
          "full:ai.studio",
          "domain:labs.google",
          "domain:notebooklm.google.com",
          "domain:jules.google.com",
          "domain:deepmind.google",
          "domain:makersuite.google.com",
          "full:alkalicore-pa.clients6.google.com",
          "full:alkalimakersuite-pa.clients6.google.com",
          "full:geminiweb-pa.clients6.google.com",
          "full:appsgenaiserver-pa.clients6.google.com",
          "full:appsgenaiserver-pa.googleapis.com",
          "domain:geller-pa.googleapis.com",
          "full:proactivebackend-pa.googleapis.com",
          "full:robinfrontend-pa.googleapis.com",
          "domain:openai.com",
          "domain:chatgpt.com",
          "domain:chat.com",
          "domain:oaistatic.com",
          "domain:oaiusercontent.com",
          "domain:sora.com",
          "geosite:openai",
          "geosite:google-gemini",
          "geosite:google"
        ],
        "outboundTag": "residential"
      },
      {
        "type": "field",
        "ip": [
          "160.79.104.0/21"
        ],
        "outboundTag": "residential"
      },
      {
        "type": "field",
        "network": "tcp,udp",
        "outboundTag": "{{DEFAULT_OUTBOUND}}"
      }
    ]
  },
  "__ROUTING_NOTICE__": "routing.mode={{ROUTING_MODE}} 由 scripts/Render-All.ps1 按 config.local.json 的 routing.mode 生成：split（默认）= 分流（Claude/AI/Google 及 socks-local 专用浏览器入口走 residential，YouTube 与其余走 direct 由 VPS 直出）；full（可选）= 服务器端全量住宅（除 blocked / 访客入口外，所有出站都走 residential）。最后一条 network=tcp,udp 规则是显式兜底，改模式请改 config.local.json 后重新 Render，不要手改本文件。",
  "__SECURITY_NOTICE__": "DO NOT MODIFY: Claude-domain traffic MUST exit via the 'residential' outbound; if it is unreachable the request must FAIL. Never add balancers/fallbackTag or any rule that makes these domains fall through to 'direct' (VPS IP). See /usr/local/etc/xray/README-DO-NOT-EDIT.md"
}
