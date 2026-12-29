#!/bin/bash
# ClamAwake 构建 — 一条命令产出 dist/ClamAwake.app（ad-hoc + Hardened Runtime + 掌闸 payload）
#
# 做六件事（设计 §7.2）：
#   1. 版本/协议一致性闸（App 版本、引擎版本、菜单文字、GateProtocol 协议版本、gate-service.sh 协议版本）
#   2. SwiftPM release 编译（ClamAwake 壳 + ClamAwakeGate 守护进程；TestHost 不入 App）
#   3. swiftc 编译引擎 vd-engine（只编译 src/ 源码，不改源码）
#   4. 组装 .app：主二进制 + vd-engine + Gate payload（daemon + gate-service.sh）+ Info.plist + 图标
#   5. 内层先、外层后签名：vd-engine / daemon(com.clamawake.gate) / App，全部 --options runtime
#   6. 自检：--verify --deep --strict --all-architectures、runtime 标志、Identifier、版本、打印 CDHash
#
# 不修改 /Applications 与 /Library（安装由 scripts/install.sh 一次管理员授权完成）。
# 用法: scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/ClamAwake.app"
APP_VERSION="0.4.1"
BUNDLE_VERSION="13"
APP_IDENTIFIER="com.clamawake.app"
DAEMON_IDENTIFIER="com.clamawake.gate"

# 版本一致性自检（评审 C-1）：包内 gate-service.sh 的版本必须与构建脚本一致，
# 不等即构建失败——版本漂移（如 0.4.0 的 bundle 12 残留）从人守改机械拦。
GATE_SH="$ROOT/shell/Resources/Gate/gate-service.sh"
GATE_APP_VERSION="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "$GATE_SH")"
GATE_BUNDLE_VERSION="$(sed -n 's/^BUNDLE_VERSION="\(.*\)"$/\1/p' "$GATE_SH")"
if [ "$GATE_APP_VERSION" != "$APP_VERSION" ] || [ "$GATE_BUNDLE_VERSION" != "$BUNDLE_VERSION" ]; then
  echo "版本漂移：gate-service.sh($GATE_APP_VERSION/$GATE_BUNDLE_VERSION) != build-app.sh($APP_VERSION/$BUNDLE_VERSION)" >&2
  exit 1
fi
GATE_PROTOCOL_SWIFT="$ROOT/shell/Sources/ClamAwakeGateCore/GateProtocol.swift"
GATE_SCRIPT="$ROOT/shell/Resources/Gate/gate-service.sh"

fail() { echo "构建中止：$*" >&2; exit 1; }

# ---- 1. 版本对账闸 ----
[ -f "$GATE_PROTOCOL_SWIFT" ] || fail "缺少 $GATE_PROTOCOL_SWIFT"
[ -f "$GATE_SCRIPT" ] || fail "缺少 $GATE_SCRIPT"

ENGINE_VERSION=$(grep -m1 'let engineVersion' "$ROOT/src/vd-engine.swift" | sed 's/.*= *"\(.*\)"/\1/' || true)
[ "$APP_VERSION" = "$ENGINE_VERSION" ] || fail "APP_VERSION($APP_VERSION) 与引擎版本常量($ENGINE_VERSION) 不一致——src/vd-engine.swift 的 engineVersion 未随版本 bump"

SWIFT_PROTOCOL_VERSION=$(sed -n 's/^[[:space:]]*public static let version = \([0-9][0-9]*\).*/\1/p' "$GATE_PROTOCOL_SWIFT" | head -n 1)
SCRIPT_PROTOCOL_VERSION=$(sed -n 's/^PROTOCOL_VERSION=\([0-9][0-9]*\).*/\1/p' "$GATE_SCRIPT" | head -n 1)
[ -n "$SWIFT_PROTOCOL_VERSION" ] || fail "读不到 GateProtocol.swift 的 GateProtocol.version"
[ -n "$SCRIPT_PROTOCOL_VERSION" ] || fail "读不到 gate-service.sh 的 PROTOCOL_VERSION"
[ "$SWIFT_PROTOCOL_VERSION" = "$SCRIPT_PROTOCOL_VERSION" ] || fail "协议版本不一致：GateProtocol.version=${SWIFT_PROTOCOL_VERSION}，gate-service.sh PROTOCOL_VERSION=$SCRIPT_PROTOCOL_VERSION"

SWIFT_SERVICE_VERSION=$(sed -n 's/^[[:space:]]*public static let serviceVersion = "\([^"]*\)".*/\1/p' "$GATE_PROTOCOL_SWIFT" | head -n 1)
[ "$SWIFT_SERVICE_VERSION" = "$APP_VERSION" ] || fail "GateProtocol.serviceVersion($SWIFT_SERVICE_VERSION) 与 APP_VERSION($APP_VERSION) 不一致"

# 菜单里显示的版本（如 caption("ClamAwake v0.4.0")）同向；读不到也算不一致
APP_MENU_VERSION=$(grep -rhoE 'ClamAwake v?[0-9]+\.[0-9]+\.[0-9]+' "$ROOT/shell/Sources/ClamAwake" | head -n 1 | sed 's/^ClamAwake v*//' || true)
if [ -z "$APP_MENU_VERSION" ]; then
  fail "读不到菜单版本文字（期望 ClamAwake v${APP_VERSION}）"
fi
if [ "$APP_MENU_VERSION" != "$APP_VERSION" ]; then
  fail "菜单版本文字(ClamAwake v$APP_MENU_VERSION) 与 APP_VERSION($APP_VERSION) 不一致"
fi

SCRIPT_PROTOCOL_CHECK=$(grep -c "^PROTOCOL_VERSION=$SCRIPT_PROTOCOL_VERSION\$" "$GATE_SCRIPT" || true)
[ "$SCRIPT_PROTOCOL_CHECK" -ge 1 ] || fail "gate-service.sh 缺少 PROTOCOL_VERSION=$SCRIPT_PROTOCOL_VERSION"
grep -q "^APP_VERSION=\"$APP_VERSION\"\$" "$GATE_SCRIPT" || fail "gate-service.sh 的 APP_VERSION 与 $APP_VERSION 不一致"

echo "==> [1/6] 版本闸通过：App/引擎/菜单=${APP_VERSION}，协议=${SWIFT_PROTOCOL_VERSION}，BundleVersion=$BUNDLE_VERSION"

# ---- 2. SwiftPM release 编译 ----
echo "==> [2/6] 编译 SwiftPM targets（ClamAwake + ClamAwakeGate，release）"
swift build --package-path "$ROOT/shell" -c release
BIN_CLAMAWAKE="$ROOT/shell/.build/release/ClamAwake"
BIN_GATE="$ROOT/shell/.build/release/ClamAwakeGate"
[ -x "$BIN_CLAMAWAKE" ] || fail "SwiftPM 未产出 ClamAwake：$BIN_CLAMAWAKE"
[ -x "$BIN_GATE" ] || fail "SwiftPM 未产出 ClamAwakeGate：$BIN_GATE"

# ---- 3. 组装 ----
echo "==> [3/6] 组装 .app 骨架 + 引擎 + Gate payload"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Gate"
cp "$BIN_CLAMAWAKE" "$APP/Contents/MacOS/ClamAwake"
chmod 755 "$APP/Contents/MacOS/ClamAwake"
cp "$BIN_GATE" "$APP/Contents/Resources/Gate/com.clamawake.gate"
chmod 755 "$APP/Contents/Resources/Gate/com.clamawake.gate"
cp "$GATE_SCRIPT" "$APP/Contents/Resources/Gate/gate-service.sh"
chmod 755 "$APP/Contents/Resources/Gate/gate-service.sh"
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "==> [3/6] 编译引擎 vd-engine 入 Resources（只编译 src/ 源码，不改源码）"
# 入口文件须名 main.swift（swiftc 多文件编译的顶层代码入口）——临时目录组装，不改源码
ENGINE_TMP="$(mktemp -d)"
trap 'rm -rf "$ENGINE_TMP"' EXIT
cp "$ROOT/src/vd-engine.swift" "$ENGINE_TMP/main.swift"
cp "$ROOT/shell/Sources/ClamAwakeGateCore/DisplayIdentity.swift" "$ENGINE_TMP/DisplayIdentity.swift"
swiftc -O "$ENGINE_TMP/main.swift" "$ENGINE_TMP/DisplayIdentity.swift" -o "$APP/Contents/Resources/vd-engine"
rm -rf "$ENGINE_TMP"
chmod 755 "$APP/Contents/Resources/vd-engine"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh-Hans</string>
	<key>CFBundleDisplayName</key>
	<string>ClamAwake</string>
	<key>CFBundleExecutable</key>
	<string>ClamAwake</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>com.clamawake.app</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>ClamAwake</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${APP_VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${BUNDLE_VERSION}</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

# ---- 4. 签名（内层先、外层后；全部 Hardened Runtime） ----
echo "==> [4/6] 签名（vd-engine → daemon → App，--options runtime）"
codesign --force --sign - --options runtime "$APP/Contents/Resources/vd-engine"
codesign --force --sign - --options runtime --identifier "$DAEMON_IDENTIFIER" "$APP/Contents/Resources/Gate/com.clamawake.gate"
codesign --force --sign - --options runtime "$APP"

# ---- 5. 自检 ----
echo "==> [5/6] 自检（签名/runtime/identifier/版本/payload）"
codesign --verify --deep --strict --all-architectures "$APP" || fail "codesign --verify --deep --strict 失败"

app_dv=$(codesign -dv --verbose=4 "$APP" 2>&1)
daemon_dv=$(codesign -dv --verbose=4 "$APP/Contents/Resources/Gate/com.clamawake.gate" 2>&1)
engine_dv=$(codesign -dv --verbose=4 "$APP/Contents/Resources/vd-engine" 2>&1)
printf '%s\n' "$app_dv" | grep -q "^Identifier=$APP_IDENTIFIER\$" || fail "App Identifier 不是 $APP_IDENTIFIER"
printf '%s\n' "$app_dv" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || fail "App 未启用 Hardened Runtime"
printf '%s\n' "$daemon_dv" | grep -q "^Identifier=$DAEMON_IDENTIFIER\$" || fail "daemon Identifier 不是 $DAEMON_IDENTIFIER"
printf '%s\n' "$daemon_dv" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || fail "daemon 未启用 Hardened Runtime"
printf '%s\n' "$engine_dv" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || fail "vd-engine 未启用 Hardened Runtime"
[ -x "$APP/Contents/Resources/Gate/gate-service.sh" ] || fail "gate-service.sh 不可执行"

plist_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
plist_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
plist_ident=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")
[ "$plist_version" = "$APP_VERSION" ] || fail "Info.plist CFBundleShortVersionString=${plist_version}，期望 $APP_VERSION"
[ "$plist_build" = "$BUNDLE_VERSION" ] || fail "Info.plist CFBundleVersion=${plist_build}，期望 $BUNDLE_VERSION"
[ "$plist_ident" = "$APP_IDENTIFIER" ] || fail "Info.plist CFBundleIdentifier=${plist_ident}，期望 $APP_IDENTIFIER"

engine_ver_out=$("$APP/Contents/Resources/vd-engine" version 2>/dev/null || true)
case "$engine_ver_out" in *"$APP_VERSION"*) ;; *) fail "vd-engine version 输出不含 ${APP_VERSION}（实际：${engine_ver_out:-空}）" ;; esac

# ---- 6. 打印 CDHash（供安装/排障；不在此钉 pin，pin 由安装时按已安装 App/daemon 计算写入） ----
APP_CDHASH=$(codesign --display --verbose=4 --arch arm64 "$APP" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p' | head -n 1)
DAEMON_CDHASH=$(codesign --display --verbose=4 --arch arm64 "$APP/Contents/Resources/Gate/com.clamawake.gate" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p' | head -n 1)
[ -n "$APP_CDHASH" ] || fail "无法解析 App CDHash"
[ -n "$DAEMON_CDHASH" ] || fail "无法解析 daemon CDHash"
echo "==> [6/6] 构建完成: $APP"
echo "APP_CDHASH=$APP_CDHASH"
echo "DAEMON_CDHASH=$DAEMON_CDHASH"
echo "VERSION=$APP_VERSION BUILD=$BUNDLE_VERSION PROTOCOL=$SWIFT_PROTOCOL_VERSION"
