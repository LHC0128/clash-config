#!/usr/bin/env bash
# 把生成的配置安全地替换到 VPS：备份 → 校验 → 替换 → 重启 → 校验监听。
# 测试或启动失败会自动回滚。
#
# 用法（在 VPS 上，root）：
#   bash deploy.sh /tmp/xray-config.json
#   bash deploy.sh /tmp/xray-config.json /tmp/sing-box.json <HY2_CERT_DOMAIN>
#
# 第二个参数（可选）是 Hysteria2 旁路的 sing-box 配置：给了就会同时部署/重启 sing-box-hy2.service，
# 并在证书不存在时用 certbot（standalone, HTTP-01, 80/tcp）签发 Let's Encrypt 证书。
#
# 环境变量：
#   XRAY_CONFIG=/usr/local/etc/xray/config.json        Xray 目标路径
#   SINGBOX_CONFIG=/etc/sing-box/hy2.json              sing-box 目标路径
#   HY2_CERT_DOMAIN=<域名>                             证书域名（也可作为第 3 个参数传入）
#   BACKUP_DIR=/root                                   备份目录
#   NO_LOCK=1                                          跳过 chattr +i（临时调试用）
#   XRAY_LOCATION_ASSET=/usr/local/share/xray          geo 数据目录

set -euo pipefail

SRC="${1:-/tmp/xray-config.json}"
HY2_SRC="${2:-}"
HY2_DOMAIN="${3:-${HY2_CERT_DOMAIN:-}}"
TARGET="${XRAY_CONFIG:-/usr/local/etc/xray/config.json}"
SB_TARGET="${SINGBOX_CONFIG:-/etc/sing-box/hy2.json}"
ASSET="${XRAY_LOCATION_ASSET:-/usr/local/share/xray}"

log() { echo "[deploy] $*" >&2; }
die() { echo "[deploy] $*" >&2; exit 1; }

case "${SRC}" in
  -h|--help)
    sed -n '2,22p' "$0"
    exit 0
    ;;
esac

[ "$(id -u)" = "0" ] || die "需要 root 运行：ssh ... 'sudo bash /tmp/clash-deploy.sh ...'"
[ -f "$SRC" ] || die "找不到配置：$SRC"
command -v xray >/dev/null 2>&1 || die "没有 xray：先按 docs/vps.md 第 1 步安装"
systemctl cat xray.service >/dev/null 2>&1 || die "没有 xray.service：先按 docs/vps.md 第 1 步安装"
[ -d "$(dirname "$TARGET")" ] || die "目录不存在：$(dirname "$TARGET")"

TS=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR="${BACKUP_DIR:-/root}"
mkdir -p "$BACKUP_DIR" 2>/dev/null || true
BACKUP=""
if [ -f "$TARGET" ]; then
  BACKUP="$BACKUP_DIR/xray-backup-$TS.json"
  cp -a "$TARGET" "$BACKUP"
  log "已备份原配置：$BACKUP"
else
  log "目标不存在，按首次安装处理：$TARGET"
fi

TMP="/tmp/xray-test-$TS.json"
cp "$SRC" "$TMP"
chmod 640 "$TMP"
log "测试新配置..."
if ! XRAY_LOCATION_ASSET="$ASSET" xray run -test -config "$TMP" >&2; then
  rm -f "$TMP"
  die "配置测试失败，线上配置没有改动"
fi

chattr -i "$TARGET" 2>/dev/null || true
systemctl stop xray || true
if ! mv "$TMP" "$TARGET"; then
  systemctl start xray || true
  die "替换配置失败，已尝试恢复原服务"
fi
if getent group xray >/dev/null 2>&1; then
  chown root:xray "$TARGET" || true
else
  chown root:root "$TARGET" || true
fi
chmod 640 "$TARGET"

systemctl start xray || true
sleep 2
if ! systemctl is-active --quiet xray; then
  log "xray 启动失败，回滚"
  journalctl -u xray -n 30 --no-pager >&2 || true
  if [ -n "$BACKUP" ] && [ -f "$BACKUP" ]; then
    chattr -i "$TARGET" 2>/dev/null || true
    cp -a "$BACKUP" "$TARGET"
    if getent group xray >/dev/null 2>&1; then chown root:xray "$TARGET" || true; fi
    chmod 640 "$TARGET"
    systemctl start xray || true
    log "已回滚到 $BACKUP"
  else
    log "没有备份可回滚（首次安装）"
  fi
  exit 1
fi

if [ "${NO_LOCK:-0}" != "1" ]; then
  chattr +i "$TARGET" 2>/dev/null || log "chattr +i 失败（文件系统不支持，跳过）"
fi

log "xray 已重启。当前监听："
ss -lntp 2>/dev/null | grep -E ':443|:1080|:8443' >&2 || log "没看到 443/1080：检查配置和防火墙/安全组"

# ============================================================================
# Hysteria2 旁路（可选）：sing-box-hy2.service + Let's Encrypt 证书
# ============================================================================
if [ -n "$HY2_SRC" ]; then
  [ -f "$HY2_SRC" ] || die "找不到 sing-box 配置：$HY2_SRC"
  command -v sing-box >/dev/null 2>&1 || die "没有 sing-box：先在 VPS 上安装（curl -fsSL https://sing-box.app/install.sh | sh）"
  command -v certbot >/dev/null 2>&1 || die "没有 certbot：apt-get update && apt-get install -y certbot"
  [ -n "$HY2_DOMAIN" ] || die "缺少证书域名：bash deploy.sh <xray> <sing-box> <cert-domain>（或设置 HY2_CERT_DOMAIN）"

  CERT_DIR="/etc/letsencrypt/live/$HY2_DOMAIN"
  if [ ! -f "$CERT_DIR/fullchain.pem" ] || [ ! -f "$CERT_DIR/privkey.pem" ]; then
    log "签发 Let's Encrypt 证书：$HY2_DOMAIN（standalone HTTP-01，需要 80/tcp 可达）"
    if command -v ufw >/dev/null 2>&1; then ufw allow 80/tcp >/dev/null 2>&1 || true; fi
    certbot certonly --standalone --http-01-port 80 -d "$HY2_DOMAIN" \
      --register-unsafely-without-email --agree-tos -n >&2 \
      || die "certbot 签发失败：确认域名 $HY2_DOMAIN 解析到本机、80/tcp 没有被占用/被墙"
  else
    log "证书已存在，跳过签发：$CERT_DIR"
  fi

  TMP_SB="/tmp/singbox-test-$TS.json"
  cp "$HY2_SRC" "$TMP_SB"
  chmod 600 "$TMP_SB"
  log "测试 sing-box 配置..."
  if ! sing-box check -c "$TMP_SB" >&2; then
    rm -f "$TMP_SB"
    die "sing-box 配置校验失败，线上配置没有改动"
  fi

  mkdir -p "$(dirname "$SB_TARGET")"
  install -m 600 -o root -g root "$TMP_SB" "$SB_TARGET"
  rm -f "$TMP_SB"

  cat > /etc/systemd/system/sing-box-hy2.service <<'UNIT'
[Unit]
Description=sing-box Hysteria2 sidecar (hy2 -> local xray)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/sing-box run -c /etc/sing-box/hy2.json
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT

  mkdir -p /etc/letsencrypt/renewal-hooks/deploy
  printf '#!/bin/sh\nsystemctl restart sing-box-hy2\n' > /etc/letsencrypt/renewal-hooks/deploy/sing-box-hy2.sh
  chmod 755 /etc/letsencrypt/renewal-hooks/deploy/sing-box-hy2.sh

  systemctl daemon-reload
  systemctl enable sing-box-hy2 >/dev/null 2>&1 || true
  systemctl restart sing-box-hy2
  sleep 2
  if ! systemctl is-active --quiet sing-box-hy2; then
    journalctl -u sing-box-hy2 -n 40 --no-pager >&2 || true
    die "sing-box-hy2 启动失败（Xray 已正常部署）"
  fi

  if command -v ufw >/dev/null 2>&1; then
    ufw allow 80/tcp >/dev/null 2>&1 || true
    ufw allow 443/udp >/dev/null 2>&1 || true
    ufw allow 8443/udp >/dev/null 2>&1 || true
  fi

  log "sing-box-hy2 已启动。当前 UDP 监听："
  ss -ulnp 2>/dev/null | grep -E ':(443|8443) ' >&2 || log "没看到 UDP 443/8443：检查配置和防火墙/安全组"
fi

exit 0
