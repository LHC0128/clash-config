{
  "log": {
    "level": "info",
    "timestamp": true
  },
  "inbounds": [
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": {{HY2_PORT}},
      "users": [
        {
          "name": "rnvps",
          "password": "{{HY2_PASSWORD}}"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "{{HY2_CERT_DOMAIN}}",
        "alpn": ["h3"],
        "certificate_path": "{{HY2_CERT_PATH}}",
        "key_path": "{{HY2_KEY_PATH}}"
      },
      "masquerade": "https://www.bing.com/"
    },
    {
      "type": "hysteria2",
      "tag": "hy2-in-alt",
      "listen": "::",
      "listen_port": {{HY2_ALT_PORT}},
      "users": [
        {
          "name": "rnvps",
          "password": "{{HY2_PASSWORD}}"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "{{HY2_CERT_DOMAIN}}",
        "alpn": ["h3"],
        "certificate_path": "{{HY2_CERT_PATH}}",
        "key_path": "{{HY2_KEY_PATH}}"
      },
      "masquerade": "https://www.bing.com/"
    }
  ],
  "outbounds": [
    {
      "type": "socks",
      "tag": "to-xray",
      "server": "127.0.0.1",
      "server_port": {{HY2_BRIDGE_PORT}}
    }
  ],
  "route": {
    "rules": [
      {
        "action": "reject",
        "network": "udp"
      }
    ],
    "final": "to-xray"
  }
}
