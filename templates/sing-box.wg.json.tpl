{
  "log": { "level": "warn" },
  "dns": {
    "servers": [
      { "type": "tcp", "tag": "dns-tcp", "server": "8.8.8.8", "detour": "to-xray" }
    ],
    "final": "dns-tcp"
  },
  "endpoints": [
    {
      "type": "wireguard",
      "tag": "wg-phone",
      "address": ["10.77.0.1/24"],
      "private_key": "REPLACE_SERVER_PRIVATE_KEY",
      "listen_port": 51820,
      "peers": [
        {
          "public_key": "REPLACE_CLIENT_PUBLIC_KEY",
          "pre_shared_key": "REPLACE_PRESHARED_KEY",
          "allowed_ips": ["10.77.0.2/32"]
        }
      ]
    }
  ],
  "outbounds": [
    { "type": "socks", "tag": "to-xray", "server": "127.0.0.1", "server_port": 10080 }
  ],
  "route": {
    "rules": [
      { "port": 53, "action": "hijack-dns" },
      { "ip_version": 6, "action": "reject" },
      { "network": "udp", "action": "reject" }
    ],
    "final": "to-xray"
  }
}
