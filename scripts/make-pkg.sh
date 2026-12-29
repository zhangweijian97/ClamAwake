#!/bin/bash
# ClamAwake pkg 打包 — 一条命令产出 dist/ClamAwake-<ver>.pkg（Lulu 式双击安装）
#
# 与 install.sh 路线的分工：
#   - install.sh：命令行安装/升级，用户态两拍 + osascript 管理员授权框（密码）。
#   - make-pkg.sh 产物：双击 .pkg → Installer.app 授权框（支持 Touch ID，不输密码）。
#     preinstall/postinstall 已是 root，不再走 osascript 弹框，直接执行同一条特权序列
#     （gate-service.sh replace），特权动作语义与 install.sh 完全一致。
#
# 流程（pkgbuild/productbuild）：
#   1. 前置校验：dist/ClamAwake.app 存在、codesign 验签、版本闸
#      （Info.plist CFBundleShortVersionString == gate-service.sh APP_VERSION；
#       CFBundleVersion == gate-service.sh BUNDLE_VERSION）。
#   2. staging 组装：payload（Applications/ClamAwake.app）+ scripts（pkg/preinstall、pkg/postinstall）。
#   3. pkgbuild 出组件包 → productbuild 出 dist/ClamAwake-<ver>.pkg。
#   4. 自检：pkgutil --expand 核对结构（PackageInfo 版本、scripts 齐全可执行、payload 存在）。
#
# 不做真实安装（真实安装由用户双击触发）；不动 /Applications 与 /Library。
# 用法：scripts/make-pkg.sh（先跑 scripts/build-app.sh 保证 dist/ClamAwake.app 是当前源码的构建）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/ClamAwake.app"
PKG_SCRIPTS_SRC="$ROOT/scripts/pkg"
APP_IDENTIFIER="com.clamawake.app"
PB=/usr/libexec/PlistBuddy

fail() { echo "打包中止：$*" >&2; exit 1; }

# ---- 1. 前置校验 ----
[ -d "$APP" ] || fail "缺少 $APP——先跑 scripts/build-app.sh"
[ -x "$APP/Contents/MacOS/ClamAwake" ] || fail "App 主二进制不可执行：$APP/Contents/MacOS/ClamAwake"
GATE_SH="$APP/Contents/Resources/Gate/gate-service.sh"
[ -x "$GATE_SH" ] || fail "缺少可执行的 Gate payload：$GATE_SH"
DAEMON="$APP/Contents/Resources/Gate/com.clamawake.gate"
[ -x "$DAEMON" ] || fail "缺少掌闸 daemon：$DAEMON"
codesign --verify --deep --strict "$APP" || fail "App 签名验证失败（codesign --verify --deep --strict）"

PLIST="$APP/Contents/Info.plist"
APP_VERSION="$("$PB" -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUNDLE_VERSION="$("$PB" -c 'Print :CFBundleVersion' "$PLIST")"
GATE_APP_VERSION="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "$GATE_SH")"
GATE_BUNDLE_VERSION="$(sed -n 's/^BUNDLE_VERSION="\(.*\)"$/\1/p' "$GATE_SH")"
[ -n "$APP_VERSION" ] && [ -n "$BUNDLE_VERSION" ] || fail "读不到 Info.plist 版本"
[ -n "$GATE_APP_VERSION" ] && [ -n "$GATE_BUNDLE_VERSION" ] || fail "读不到 gate-service.sh 版本头"
[ "$APP_VERSION" = "$GATE_APP_VERSION" ] || fail "版本漂移：Info.plist($APP_VERSION) != gate-service.sh($GATE_APP_VERSION)"
[ "$BUNDLE_VERSION" = "$GATE_BUNDLE_VERSION" ] || fail "BundleVersion 漂移：Info.plist($BUNDLE_VERSION) != gate-service.sh($GATE_BUNDLE_VERSION)"

for s in preinstall postinstall; do
  [ -f "$PKG_SCRIPTS_SRC/$s" ] || fail "缺少 $PKG_SCRIPTS_SRC/$s"
  bash -n "$PKG_SCRIPTS_SRC/$s" || fail "$s 语法错误"
done

PKG_OUT="$DIST/ClamAwake-$APP_VERSION.pkg"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/clamawake-pkg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# ---- 2. staging 组装 ----
echo "==> [2/4] staging：payload + scripts"
mkdir -p "$STAGE/payload/Applications" "$STAGE/scripts"
cp -Rp "$APP" "$STAGE/payload/Applications/ClamAwake.app"
cp "$PKG_SCRIPTS_SRC/preinstall" "$PKG_SCRIPTS_SRC/postinstall" "$STAGE/scripts/"
chmod 755 "$STAGE/scripts/preinstall" "$STAGE/scripts/postinstall"

# ---- 3. pkgbuild + productbuild ----
echo "==> [3/4] pkgbuild（组件包）→ productbuild（分发包）"
CORE_PKG="$STAGE/ClamAwake-core.pkg"
pkgbuild --root "$STAGE/payload" \
  --identifier "$APP_IDENTIFIER" \
  --version "$APP_VERSION" \
  --scripts "$STAGE/scripts" \
  --ownership recommended \
  "$CORE_PKG"

DIST_XML="$STAGE/distribution.xml"
cat > "$DIST_XML" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>ClamAwake</title>
  <options customize="never" require-scripts="false"/>
  <domains enable_local_system="true"/>
  <choices-outline>
    <line choice="default"/>
  </choices-outline>
  <choice id="default" title="ClamAwake">
    <pkg-ref id="$APP_IDENTIFIER"/>
  </choice>
  <pkg-ref id="$APP_IDENTIFIER">ClamAwake-core.pkg</pkg-ref>
</installer-gui-script>
XML
productbuild --distribution "$DIST_XML" \
  --package-path "$STAGE" \
  "$PKG_OUT"

# ---- 4. 自检 ----
echo "==> [4/4] 自检：pkgutil --expand 结构核对"
EXPAND="$STAGE/expand"
pkgutil --expand "$PKG_OUT" "$EXPAND" || fail "pkgutil --expand 失败"
[ -f "$EXPAND/Distribution" ] || fail "分发包缺 Distribution 清单"
CORE_DIR="$(find "$EXPAND" -name '*.pkg' -maxdepth 2 -type d | head -n 1)"
[ -n "$CORE_DIR" ] || fail "展开结果里找不到组件包"
[ -f "$CORE_DIR/PackageInfo" ] || fail "组件包缺 PackageInfo"
grep -q "version=\"$APP_VERSION\"" "$CORE_DIR/PackageInfo" || fail "PackageInfo 版本不是 $APP_VERSION"
[ -x "$CORE_DIR/Scripts/preinstall" ] || fail "包内 Scripts/preinstall 缺失或不可执行"
[ -x "$CORE_DIR/Scripts/postinstall" ] || fail "包内 Scripts/postinstall 缺失或不可执行"
FULL="$STAGE/full"
pkgutil --expand-full "$PKG_OUT" "$FULL" || fail "pkgutil --expand-full 失败"
[ -d "$FULL/ClamAwake-core.pkg/Payload/Applications/ClamAwake.app" ] || fail "包内 payload 缺 Applications/ClamAwake.app"
[ -x "$FULL/ClamAwake-core.pkg/Payload/Applications/ClamAwake.app/Contents/Resources/Gate/gate-service.sh" ] || fail "包内 Gate payload 的 gate-service.sh 缺失或不可执行"

SIZE="$(du -h "$PKG_OUT" | awk '{print $1}')"
echo "==> 完成：${PKG_OUT}（${SIZE}）版本 ${APP_VERSION} build ${BUNDLE_VERSION}"
