#!/usr/bin/env bash
# 把生成的 Xray 配置安全地替换到 VPS：备份 → xray run -test → 替换 → 重启 → 校验监听 → chattr +i 上锁。
# 测试或启动失败会自动回滚到备份。
#
# 用法（在 VPS 上，root）：
#   bash deploy.sh /tmp/xray-config.json
#
# 环境变量：
#   XRAY_CONFIG=/usr/local/etc/xray/config.json   目标路径
#   BACKUP_DIR=/root                             备份目录
#   NO_LOCK=1                                    跳过 chattr +i（临时调试用）
#   XRAY_LOCATION_ASSET=/usr/local/share/xray    geo 数据目录
#
# 只动 Xray 配置文件本身；不改 SSH、防火墙、其它服务。

set -euo pipefail

SRC="${1:-/tmp/xray-config.json}"
TARGET="${XRAY_CONFIG:-/usr/local/etc/xray/config.json}"
ASSET="${XRAY_LOCATION_ASSET:-/usr/local/share/xray}"

log() { echo "[deploy] $*" >&2; }
die() { echo "[deploy] $*" >&2; exit 1; }

case "${SRC}" in
  -h|--help)
    sed -n '2,14p' "$0"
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
exit 0
