#!/bin/bash
# ClamAwake DMG 打包 — 产出 dist/ClamAwake.dmg（设计 §7.3）
#
# 1. 调用 scripts/build-app.sh（构 App + ClamAwakeGate + Gate payload，ad-hoc + Hardened Runtime）
# 2. 打包前核对 App 内 Contents/Resources/Gate/{com.clamawake.gate,gate-service.sh}、签名可验、可执行位
# 3. 暂存目录放 ClamAwake.app + /Applications 符号链接，hdiutil 打压缩 UDZO
# 4. hdiutil verify + 挂载 DMG 再核对一遍 App payload；install.sh 不打包进 DMG（独立发版资产）
#
# 用法: scripts/make-dmg.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/ClamAwake.app"
STAGE="$DIST/dmg-stage"
DMG="$DIST/ClamAwake.dmg"
MNT=""

fail() { echo "打包中止：$*" >&2; exit 1; }

cleanup() {
  if [ -n "$MNT" ] && [ -d "$MNT" ]; then
    hdiutil detach "$MNT" >/dev/null 2>&1 || true
    rmdir "$MNT" 2>/dev/null || true
  fi
}
trap cleanup EXIT

check_app() {
  local app="$1" label="$2" dv
  [ -d "$app" ] || fail "$label 不存在: $app"
  [ -f "$app/Contents/Resources/Gate/com.clamawake.gate" ] || fail "$label 缺少 Gate/com.clamawake.gate"
  [ -x "$app/Contents/Resources/Gate/com.clamawake.gate" ] || fail "$label 的 Gate/com.clamawake.gate 不可执行"
  [ -f "$app/Contents/Resources/Gate/gate-service.sh" ] || fail "$label 缺少 Gate/gate-service.sh"
  [ -x "$app/Contents/Resources/Gate/gate-service.sh" ] || fail "$label 的 Gate/gate-service.sh 不可执行"
  [ -x "$app/Contents/Resources/vd-engine" ] || fail "$label 缺少可执行 vd-engine"
  codesign --verify --deep --strict --all-architectures "$app" || fail "$label 签名校验失败"
  dv="$(codesign -dv --verbose=4 "$app" 2>&1)" || fail "$label 无法读取签名信息"
  printf '%s\n' "$dv" | grep -q '^Identifier=com\.clamawake\.app$' || fail "$label Identifier 不是 com.clamawake.app"
  printf '%s\n' "$dv" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || fail "$label 未启用 Hardened Runtime"
  dv="$(codesign -dv --verbose=4 "$app/Contents/Resources/Gate/com.clamawake.gate" 2>&1)" || fail "$label daemon 无法读取签名信息"
  printf '%s\n' "$dv" | grep -q '^Identifier=com\.clamawake\.gate$' || fail "$label daemon Identifier 不是 com.clamawake.gate"
  printf '%s\n' "$dv" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || fail "$label daemon 未启用 Hardened Runtime"
}

"$ROOT/scripts/build-app.sh"

echo "==> 打包前核对 App 内 Gate payload 与签名"
check_app "$APP" "dist/ClamAwake.app"

echo "==> 组装 DMG 暂存目录（App + Applications 快捷方式）"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

echo "==> 生成 DMG"
rm -f "$DMG"
hdiutil create -volname "ClamAwake" -srcfolder "$STAGE" -ov -format UDZO "$DMG"

echo "==> 校验 DMG（hdiutil verify + 挂载核对）"
hdiutil verify "$DMG"
MNT="$DIST/.dmg-verify-mnt-$$"
mkdir -p "$MNT"
hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MNT" >/dev/null
[ -L "$MNT/Applications" ] || fail "DMG 内缺少 /Applications 快捷方式"
check_app "$MNT/ClamAwake.app" "DMG 内 ClamAwake.app"
hdiutil detach "$MNT" >/dev/null
rmdir "$MNT"
MNT=""

echo "打包完成: $DMG"
echo "发版资产：$DMG + $ROOT/scripts/install.sh（install.sh 不打包进 DMG，同批上传）"
