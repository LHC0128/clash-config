#!/usr/bin/env bash
# 在 VPS 上探测本项目的必填参数：UUID / REALITY 密钥 / shortId、VPS 出口 IP、静态住宅代理的真实出口 IP 和城市。
#
# 用法：
#   bash bootstrap.sh                    # 没有参数时，按提示输入住宅代理的 5 个值（密码不回显）
#   bash bootstrap.sh /tmp/env.txt       # 从文件读（由 scripts/Init-Config.ps1 生成，权限 600，读完即删）
#   bash bootstrap.sh --install-xray     # VPS 上没装 xray 时，用官方脚本装
#   bash bootstrap.sh --install-hy2      # 装 Hysteria2 依赖（certbot + sing-box，并放行 80/tcp、443/udp、8443/udp）
#
# 只读：不修改 /usr/local/etc/xray/config.json，也不重启 xray 服务。
# 输出：一段带标记的 JSON，Windows 上的 scripts/Init-Config.ps1 会解析它。

set -uo pipefail
umask 077

INSTALL_XRAY=0
INSTALL_HY2=0
ENVFILE=""

for a in "$@"; do
  case "$a" in
    --install-xray) INSTALL_XRAY=1 ;;
    --install-hy2) INSTALL_HY2=1 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    -*)
      echo "[bootstrap] 未知参数：$a" >&2
      exit 2
      ;;
    *)
      ENVFILE="$a"
      ;;
  esac
done

RES_PROTOCOL="${RES_PROTOCOL:-}"
RES_HOST="${RES_HOST:-}"
RES_PORT="${RES_PORT:-}"
RES_USER="${RES_USER:-}"
RES_PASS="${RES_PASS:-}"

if [ -n "$ENVFILE" ] && [ -f "$ENVFILE" ]; then
  chmod 600 "$ENVFILE" 2>/dev/null || true
  # shellcheck disable=SC1090
  . "$ENVFILE"
  rm -f "$ENVFILE"
fi

if [ -z "$RES_HOST" ]; then
  echo "[bootstrap] 没收到住宅代理参数，按提示输入（密码不回显）：" >&2
  read -r -p "  静态IP host: " RES_HOST
  read -r -p "  端口 [1080]: " RES_PORT
  RES_PORT="${RES_PORT:-1080}"
  read -r -p "  用户名（IP 白名单模式留空）: " RES_USER
  if [ -n "$RES_USER" ]; then
    read -r -s -p "  密码: " RES_PASS
    echo >&2
  fi
  read -r -p "  协议 [socks5]: " RES_PROTOCOL
  RES_PROTOCOL="${RES_PROTOCOL:-socks5}"
fi

have_xray() { command -v xray >/dev/null 2>&1; }

if ! have_xray && [ "$INSTALL_XRAY" = "1" ]; then
  echo "[bootstrap] VPS 上没有 xray，执行官方安装脚本..." >&2
  bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install >&2 \
    || echo "[bootstrap] Xray 安装失败" >&2
fi

if [ "$INSTALL_HY2" = "1" ]; then
  echo "[bootstrap] 安装 Hysteria2 依赖：certbot + sing-box（默认入口，证书用 Let's Encrypt）" >&2
  if ! command -v certbot >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -y >/dev/null 2>&1 || true
      DEBIAN_FRONTEND=noninteractive apt-get install -y certbot >&2 || echo "[bootstrap] certbot 安装失败：手动 apt-get install -y certbot" >&2
    else
      echo "[bootstrap] 非 Debian/Ubuntu：请手动安装 certbot" >&2
    fi
  fi
  if ! command -v sing-box >/dev/null 2>&1; then
    curl -fsSL https://sing-box.app/install.sh | sh >&2 || echo "[bootstrap] sing-box 安装失败：手动执行 curl -fsSL https://sing-box.app/install.sh | sh" >&2
    # 官方包会带一个默认 sing-box.service（无配置会启动失败）；本项目用独立的 sing-box-hy2.service
    systemctl disable --now sing-box >/dev/null 2>&1 || true
  fi
  if command -v ufw >/dev/null 2>&1; then
    ufw allow 80/tcp >/dev/null 2>&1 || true
    ufw allow 443/udp >/dev/null 2>&1 || true
    ufw allow 8443/udp >/dev/null 2>&1 || true
  fi
  echo "[bootstrap] certbot: $(command -v certbot || echo 未安装)  sing-box: $(command -v sing-box || echo 未安装)" >&2
fi

XRAY_OK=false
XRAY_VER=""
UUID=""
GUEST_UUID=""
IPAD_UUID=""
PRIV=""
PUB=""
SHORTID=""

if have_xray; then
  XRAY_OK=true
  XRAY_VER=$(xray version 2>/dev/null | head -n1 | tr -cd 'A-Za-z0-9._ -' | cut -c1-60)
  UUID=$(xray uuid 2>/dev/null | tr -d '\r\n ')
  GUEST_UUID=$(xray uuid 2>/dev/null | tr -d '\r\n ')
  IPAD_UUID=$(xray uuid 2>/dev/null | tr -d '\r\n ')
  KEYS=$(xray x25519 2>/dev/null || true)
  PRIV=$(printf '%s\n' "$KEYS" | sed -n 's/^[[:space:]]*Private[ ]*[Kk]ey:[[:space:]]*//p' | head -n1 | tr -d '\r')
  PUB=$(printf '%s\n' "$KEYS" | sed -n 's/^[[:space:]]*Public[ ]*[Kk]ey:[[:space:]]*//p' | head -n1 | tr -d '\r')
  if [ -z "$PUB" ]; then
    # Xray 25.x 起 x25519 输出改成 PrivateKey / Password / Hash32
    PUB=$(printf '%s\n' "$KEYS" | sed -n 's/^[[:space:]]*Password:[[:space:]]*//p' | head -n1 | tr -d '\r')
  fi
  SHORTID=$(openssl rand -hex 8 2>/dev/null || od -An -N8 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
fi

PUB_IP=$(curl -4 -fsS --max-time 8 https://api.ipify.org 2>/dev/null | tr -d '\r\n ' || true)
if ! printf '%s' "$PUB_IP" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'; then
  PUB_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
fi

json_str() {
  printf '%s' "${1:-}" | grep -o "\"${2}\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -n1 \
    | sed 's/^[^:]*:[[:space:]]*"//; s/"$//'
}

RES_OK=false
RES_IP=""
RES_CITY=""
RES_REGION=""
RES_COUNTRY=""
RES_ERR=""

if ! command -v curl >/dev/null 2>&1; then
  RES_ERR="VPS 上没有 curl：apt-get update && apt-get install -y curl"
elif [ -n "$RES_HOST" ] && [ -n "$RES_PORT" ]; then
  case "$RES_PROTOCOL" in
    http) PROXY_SCHEME="http" ;;
    *) PROXY_SCHEME="socks5h" ;;
  esac
  PROXY_URL="$PROXY_SCHEME://$RES_HOST:$RES_PORT"
  AUTH_ARGS=()
  if [ -n "$RES_USER" ]; then
    AUTH_ARGS=(--proxy-user "$RES_USER:$RES_PASS")
  fi

  BODY=$(curl -fsS --max-time 25 --proxy "$PROXY_URL" ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} https://ipinfo.io/json 2>/dev/null || true)
  if [ -n "$BODY" ]; then
    RES_IP=$(json_str "$BODY" ip)
    RES_CITY=$(json_str "$BODY" city)
    RES_REGION=$(json_str "$BODY" region)
    RES_COUNTRY=$(json_str "$BODY" country)
  fi
  if [ -z "$RES_IP" ]; then
    RES_IP=$(curl -fsS --max-time 20 --proxy "$PROXY_URL" ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} https://api.ipify.org 2>/dev/null | tr -d '\r\n ' || true)
    if [ -n "$RES_IP" ]; then
      RES_ERR="ipinfo.io 没响应，只拿到出口 IP"
    fi
  fi
  if [ -z "$RES_IP" ]; then
    RES_ERR="住宅代理连不上：检查 host/port/账密；IP 白名单模式要把 VPS 公网 IP $PUB_IP 加白"
  else
    RES_OK=true
    if [ -z "$RES_CITY" ] || [ -z "$RES_COUNTRY" ]; then
      GEO=$(curl -fsS --max-time 15 "https://ipinfo.io/$RES_IP/json" 2>/dev/null || true)
      [ -z "$RES_CITY" ] && RES_CITY=$(json_str "$GEO" city)
      [ -z "$RES_REGION" ] && RES_REGION=$(json_str "$GEO" region)
      [ -z "$RES_COUNTRY" ] && RES_COUNTRY=$(json_str "$GEO" country)
    fi
  fi
else
  RES_ERR="没有提供住宅代理参数"
fi

san() {
  printf '%s' "${1:-}" | tr -d '"\\' | tr -d '\r\n' | cut -c1-200
}

echo "[bootstrap] VPS 出口 IP: $PUB_IP" >&2
if [ "$RES_OK" = "true" ]; then
  echo "[bootstrap] 住宅出口: $RES_IP  $RES_CITY/$RES_COUNTRY" >&2
else
  echo "[bootstrap] 住宅出口: 失败（$RES_ERR）" >&2
fi
if [ "$XRAY_OK" != "true" ]; then
  echo "[bootstrap] VPS 上没有 xray：加 --install-xray 重跑，或先手动安装" >&2
fi

cat <<JSON
===CLASH-BOOTSTRAP-JSON===
{"publicIp":"$(san "$PUB_IP")","xray":{"installed":$XRAY_OK,"version":"$(san "$XRAY_VER")","uuid":"$(san "$UUID")","guestUuid":"$(san "$GUEST_UUID")","ipadUuid":"$(san "$IPAD_UUID")","privateKey":"$(san "$PRIV")","publicKey":"$(san "$PUB")","shortId":"$(san "$SHORTID")"},"residential":{"reachable":$RES_OK,"exitIp":"$(san "$RES_IP")","city":"$(san "$RES_CITY")","region":"$(san "$RES_REGION")","country":"$(san "$RES_COUNTRY")","error":"$(san "$RES_ERR")"}}
===END===
JSON

exit 0
