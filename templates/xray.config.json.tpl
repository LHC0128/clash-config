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
          "dest": "__VPS_SNI__:443",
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
          "dest": "__VPS_SNI__:443",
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
        "outboundTag": "direct"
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
      }
    ]
  },
  "__SECURITY_NOTICE__": "DO NOT MODIFY: Claude-domain traffic MUST exit via the 'residential' outbound; if it is unreachable the request must FAIL. Never add balancers/fallbackTag or any rule that makes these domains fall through to 'direct' (VPS IP). See /usr/local/etc/xray/README-DO-NOT-EDIT.md"
}
