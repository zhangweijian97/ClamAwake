#!/bin/bash
# ClamAwake 安装/升级/卸载脚本测试（设计/2026-12-29-开关免密-B-root掌闸服务实施单.md §9.5）
#
# 覆盖：
#   - gate-service.sh（--test-root，非 root；全部写临时目录）：
#       install（in-app）/ replace / uninstall / verify、参数与载荷拒绝、权限与原子落盘、
#       bootout→写文件→bootstrap 顺序、先撤闸再动文件、失败码 20/21/22/23、幂等、
#       --desired / --resume-desired、带空格路径
#   - install.sh（PATH 桩 + 测试接缝 CLAWAKE_INSTALL_APP / CLAWAKE_SYSTEM_ROOT）：
#       两拍 install/uninstall、取消 exit 4、失败 exit 1、恢复保活轮询、--resume-desired 判定、
#       --uninstall 分支（已安装/未安装/旧 App 内联命令）、E2E 经真 gate-service.sh replace
#   - 隔离核对：真实 pmset 的 SleepDisabled、生产 ClamAwake pid、/Applications/ClamAwake.app
#     全量 hash + mtime、/Library 无新增、系统域无 com.clamawake.gate，测试前后一致
#
# 用法：shell/Tests/Integration/gate-install-test.sh
# 调试：把下方 KEEP_TMP 改为 1 可保留临时目录。
set -u -o pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
GATE_SERVICE="$ROOT/shell/Resources/Gate/gate-service.sh"
INSTALL_SH="$ROOT/scripts/install.sh"
BUILD_APP="$ROOT/scripts/build-app.sh"
MAKE_DMG="$ROOT/scripts/make-dmg.sh"
FILE_SELF="$HERE/gate-install-test.sh"

TMP="$(mktemp -d /tmp/clamawake-install-test.XXXXXX)" || { echo "ABORT: mktemp 失败" >&2; exit 1; }
PASS=0
FAIL=0
CAP_RC=0
CAP_OUT=""
CAP_ERR=""
KEEP_TMP=0

cleanup() {
  if [ "$KEEP_TMP" = "1" ]; then
    echo "（KEEP_TMP=1）保留临时目录：$TMP"
  else
    rm -rf "$TMP" 2>/dev/null || true
  fi
}
trap cleanup EXIT

section() { printf '\n== %s ==\n' "$1"; }
ok() { PASS=$((PASS+1)); printf '  PASS: %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL: %s\n' "$1"; }
die() { printf 'ABORT: %s\n' "$*" >&2; exit 1; }

run_cap() {
  "$@" >"$TMP/cap.out" 2>"$TMP/cap.err"
  CAP_RC=$?
  CAP_OUT=$(cat "$TMP/cap.out" 2>/dev/null || true)
  CAP_ERR=$(cat "$TMP/cap.err" 2>/dev/null || true)
}
check_rc() {
  if [ "$CAP_RC" = "$1" ]; then ok "$2"; else bad "$2（期望 rc=$1，实际 rc=${CAP_RC}；stderr=$(printf '%s' "$CAP_ERR" | tr '\n' ' ' | cut -c1-200)）"; fi
}
check_eq() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3（期望 [$2]，实际 [$1]）"; fi; }
check_ne() { if [ "$1" != "$2" ]; then ok "$3"; else bad "$3（不应等于 [$2]）"; fi; }
check_contains() { if printf '%s' "$1" | grep -qF -- "$2"; then ok "$3"; else bad "$3（缺少 [$2]；实际：$(printf '%s' "$1" | tr '\n' ' ' | cut -c1-220)）"; fi; }
check_not_contains() { if printf '%s' "$1" | grep -qF -- "$2"; then bad "$3（不应含 [$2]）"; else ok "$3"; fi; }
check_file_contains() { if grep -qF -- "$2" "$1" 2>/dev/null; then ok "$3"; else bad "$3（文件 $(basename "$1") 缺 [$2]）"; fi; }
check_file_not_contains() { if grep -qF -- "$2" "$1" 2>/dev/null; then bad "$3（文件 $(basename "$1") 不应含 [$2]）"; else ok "$3"; fi; }
check_exists() { if [ -e "$1" ]; then ok "$2"; else bad "$2（不存在 $1）"; fi; }
check_not_exists() { if [ ! -e "$1" ]; then ok "$2"; else bad "$2（不应存在 $1）"; fi; }
check_mode() {
  m=$(/usr/bin/stat -f '%Lp' "$1" 2>/dev/null || true)
  if [ "$m" = "$2" ]; then ok "$3"; else bad "$3（权限期望 $2，实际 ${m}：$1）"; fi
}
check_match() {
  if printf '%s' "$1" | grep -Eq -- "$2"; then ok "$3"; else bad "$3（不匹配 /$2/；实际 [$1]）"; fi
}

file_hash() { /usr/bin/shasum -a 256 "$1" 2>/dev/null | /usr/bin/awk '{print $1}'; }
cdhash() {
  /usr/bin/codesign --display --verbose=4 --arch arm64 "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p' | /usr/bin/head -n 1
}
pb() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }
app_fullhash() {
  /usr/bin/find "$1" -type f 2>/dev/null | /usr/bin/sort | while IFS= read -r f; do /usr/bin/shasum -a 256 "$f"; done | /usr/bin/shasum -a 256 | /usr/bin/awk '{print $1}'
}
lib_clamsnap() {
  s=""
  for p in "/Library/PrivilegedHelperTools/com.clamawake.gate" "/Library/LaunchDaemons/com.clamawake.gate.plist" "/Library/Application Support/ClamAwakeGate" "/Library/Logs/ClamAwakeGate"; do
    if [ -e "$p" ]; then s="$s|1"; else s="$s|0"; fi
  done
  printf '%s' "$s"
}

# ---------- 隔离基线（测试前后核对；只读） ----------
REAL_PMSET_BEFORE=$(/usr/bin/pmset -g 2>/dev/null | grep -i sleepdisabled || true)
REAL_PIDS_BEFORE=$(/usr/bin/pgrep -f '/Applications/ClamAwake.app/Contents/MacOS/ClamAwake' 2>/dev/null | /usr/bin/sort | tr '\n' ' ' || true)
REAL_JOB_BEFORE=$(/bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1 && echo loaded || echo absent)
REAL_LIB_BEFORE=$(lib_clamsnap)
if [ -d /Applications/ClamAwake.app ]; then
  REAL_APP_EXISTS_BEFORE=1
  REAL_APPHASH_BEFORE=$(app_fullhash /Applications/ClamAwake.app)
  REAL_APPMTIME_BEFORE=$(/usr/bin/stat -f '%m' /Applications/ClamAwake.app 2>/dev/null || true)
else
  REAL_APP_EXISTS_BEFORE=0
  REAL_APPHASH_BEFORE=""
  REAL_APPMTIME_BEFORE=""
fi

section "0. 静态检查（语法 / 常量 / 设计约束）"
/bin/bash -n "$GATE_SERVICE" 2>"$TMP/syn.err"; check_eq "$?" "0" "gate-service.sh bash -n 通过"
/bin/bash -n "$BUILD_APP" 2>>"$TMP/syn.err"; check_eq "$?" "0" "build-app.sh bash -n 通过"
/bin/bash -n "$MAKE_DMG" 2>>"$TMP/syn.err"; check_eq "$?" "0" "make-dmg.sh bash -n 通过"
/bin/sh -n "$INSTALL_SH" 2>>"$TMP/syn.err"; check_eq "$?" "0" "install.sh sh -n 通过"
/bin/bash -n "$FILE_SELF" 2>>"$TMP/syn.err"; check_eq "$?" "0" "gate-install-test.sh bash -n 通过"
check_file_contains "$GATE_SERVICE" "set -euo pipefail" "gate-service.sh: set -euo pipefail"
check_file_contains "$GATE_SERVICE" "PATH=/usr/bin:/bin:/usr/sbin:/sbin" "gate-service.sh: 受限 PATH"
check_file_contains "$GATE_SERVICE" 'APP_VERSION="0.4.0"' "gate-service.sh: APP_VERSION=0.4.0"
check_file_contains "$GATE_SERVICE" "PROTOCOL_VERSION=1" "gate-service.sh: PROTOCOL_VERSION=1"
check_file_contains "$GATE_SERVICE" 'DAEMON_LABEL="com.clamawake.gate"' "gate-service.sh: 守护进程 label"
check_file_contains "$GATE_SERVICE" "--test-root 仅允许非 root 运行" "gate-service.sh: root 下拒绝 --test-root"
check_file_contains "$GATE_SERVICE" "CURRENT_UID=" "gate-service.sh: 以 id -u 判 root"
check_file_contains "$GATE_SERVICE" "MKTEMP=/usr/bin/mktemp" "gate-service.sh: 使用 mktemp"
check_file_contains "$GATE_SERVICE" "clamawake-gate.XXXXXX" "gate-service.sh: root 随机暂存目录（mktemp -d）（I-3）"
check_file_not_contains "$GATE_SERVICE" '$target.new.$$' "gate-service.sh: 无 /Applications 下 .new.\$\$ 可预测暂存名（I-3）"
check_file_not_contains "$GATE_SERVICE" '$target.old.$$' "gate-service.sh: 无 /Applications 下 .old.\$\$ 可预测暂存名（I-3）"
check_file_contains "$GATE_SERVICE" "stage_app_copy" "gate-service.sh: 先复制 App 到 root 暂存区再校验（I-3）"
check_file_contains "$GATE_SERVICE" 'validate_guard_binary "$final"' "gate-service.sh: daemon 落盘副本复验（I-3）"
check_file_contains "$GATE_SERVICE" '"$FIND" -P' "gate-service.sh: chown 防 symlink（find -P）（I-3）"
check_file_contains "$GATE_SERVICE" "chown_tree_safe" "gate-service.sh: 非跟随符号链接的 chown（I-3）"
check_file_contains "$GATE_SERVICE" "resume_desired=%s" "gate-service.sh: 输出 resume_desired（I-2）"
check_file_contains "$GATE_SERVICE" "OLD_STATE_DESIRED" "gate-service.sh: 自读旧 root state.desired（I-2）"
check_file_contains "$GATE_SERVICE" "compute_resume_desired" "gate-service.sh: root 计算 resume_desired（I-2）"
check_file_contains "$GATE_SERVICE" 'gate_val="$(read_gate_value)"' "gate-service.sh: verify_installation 核对实际 pmset（I-4）"
check_file_contains "$GATE_SERVICE" 'if gate_is_on || [ "$OLD_STATE_OWNED" = "1" ]; then' "gate-service.sh: install/replace 以 gate_is_on+旧 owned 决定撤闸（I-4）"
check_file_not_contains "$GATE_SERVICE" 'WAS_GATE_ON="1"' "gate-service.sh: 不再用 --was-gate-on 决定撤闸（I-2/I-4）"
check_file_contains "$GATE_SERVICE" "APP_EXEC_REGEX" "gate-service.sh: 按可执行路径锚定匹配 App（M-4）"
check_file_not_contains "$GATE_SERVICE" "eval " "gate-service.sh: 无 eval"
check_file_contains "$BUILD_APP" "swift build --package-path" "build-app.sh: swift build"
check_file_contains "$BUILD_APP" "ClamAwakeGate" "build-app.sh: 构 ClamAwakeGate"
check_file_contains "$BUILD_APP" "GateProtocol.swift" "build-app.sh: 读 GateProtocol.swift 协议闸"
check_file_contains "$BUILD_APP" "PROTOCOL_VERSION" "build-app.sh: 对拍 gate-service.sh PROTOCOL_VERSION"
check_file_contains "$BUILD_APP" 'APP_VERSION="0.4.0"' "build-app.sh: APP_VERSION=0.4.0"
check_file_contains "$BUILD_APP" 'BUNDLE_VERSION="12"' "build-app.sh: CFBundleVersion 12"
check_file_contains "$BUILD_APP" "CDHash" "build-app.sh: 自检打印 CDHash"
check_file_contains "$BUILD_APP" "--identifier" "build-app.sh: daemon 签名 --identifier"
RT_COUNT=$(grep -c -- "--options runtime" "$BUILD_APP" || true)
if [ "$RT_COUNT" -ge 3 ]; then ok "build-app.sh: runtime 签名点 >= 3（实际 ${RT_COUNT}）"; else bad "build-app.sh: runtime 签名点不足（${RT_COUNT}）"; fi
if grep -Eq '^(cp|ditto|mv|rm|install) [^#]*/Applications' "$BUILD_APP"; then bad "build-app.sh: 不得写 /Applications"; else ok "build-app.sh: 不写 /Applications"; fi
check_file_contains "$MAKE_DMG" "Contents/Resources/Gate/com.clamawake.gate" "make-dmg.sh: 核对 Gate daemon payload"
check_file_contains "$MAKE_DMG" "gate-service.sh" "make-dmg.sh: 核对 gate-service.sh"
check_file_contains "$MAKE_DMG" "hdiutil verify" "make-dmg.sh: hdiutil verify"
check_file_contains "$INSTALL_SH" "replace --staged-app" "install.sh: 调 gate-service.sh replace"
check_file_not_contains "$INSTALL_SH" "--resume-desired" "install.sh: 不再传 --resume-desired（I-2）"
check_file_not_contains "$INSTALL_SH" "--was-gate-on" "install.sh: 不再传 --was-gate-on（I-2）"
check_file_not_contains "$INSTALL_SH" "uninstall --stop-app" "install.sh: 不再执行 App 内 gate-service.sh 卸载（I-3）"
check_file_contains "$INSTALL_SH" "resume_desired=1" "install.sh: 只据 root 输出 resume_desired=1 决定本地 resume 键（I-2）"
check_file_contains "$INSTALL_SH" "resume_desired=0" "install.sh: 解析 root 输出 resume_desired=0"
check_file_contains "$INSTALL_SH" "resumeKeepAliveOnLaunch" "install.sh: 本地 resume 键处理"
check_file_contains "$INSTALL_SH" "uninstall-failed" "install.sh: 内联卸载核对失败返回非零（M-4）"
check_file_contains "$INSTALL_SH" '/bin/rm -rf "/Library/Application Support/ClamAwakeGate" /Library/Logs/ClamAwakeGate' "install.sh: 内联卸载删除 pin/state 与日志目录"
check_file_contains "$INSTALL_SH" 'pgrep -f "$APP_PAT"' "install.sh: 按可执行路径锚定匹配 App（M-4）"
check_file_not_contains "$INSTALL_SH" "pgrep -xq" "install.sh: 不用 pgrep -x 进程名（M-4）"
check_file_contains "$INSTALL_SH" "launchctl print system/com.clamawake.gate" "install.sh: 内联卸载核对 launchd job 已卸载"
check_file_contains "$INSTALL_SH" "SleepDisabled" "install.sh: 内联卸载核对 pmset 为 0"
check_file_contains "$INSTALL_SH" "ClamAwakeGate 目录/日志目录均不存在" "install.sh: 未安装判定含残留目录（M-4）"
check_file_contains "$INSTALL_SH" "gate_service=not_installed" "install.sh: 未安装分支输出 gate_service=not_installed"
check_file_contains "$INSTALL_SH" "--uninstall" "install.sh: --uninstall 参数"
check_file_contains "$INSTALL_SH" "已取消：未安装掌闸服务，未改动现有安装" "install.sh: 安装取消文案"
check_file_contains "$INSTALL_SH" "已卸载：电池档开关将回退为管理员密码授权；ClamAwake 已停止" "install.sh: 卸载完成文案"
check_file_contains "$INSTALL_SH" "-128" "install.sh: 识别 osascript 取消（-128）"
check_file_not_contains "$INSTALL_SH" "完成后自动恢复" "install.sh: 不再承诺换装后自动恢复（I-2 文案）"
check_file_contains "$INSTALL_SH" "换装会停止当前保活" "install.sh: 文案说明换装停止当前保活"
check_file_contains "$INSTALL_SH" "旧 root state desired=true 且 gate_owned=true" "install.sh: 文案给出自动恢复条件（旧 root state desired=true 且 gate_owned=true）"
check_file_contains "$INSTALL_SH" "旧 0.3.11 首次升级或其他情形不会自动恢复" "install.sh: 文案说明旧版首次升级等不自动恢复"
check_file_contains "$INSTALL_SH" "装完后需手动开启：菜单，或 CLI 两拍 + 确认窗" "install.sh: 文案说明手动开启方式"
check_file_contains "$INSTALL_SH" "安装/升级会同时清除残留的禁睡闸" "install.sh: 文案说明清除残留禁睡闸"

section "1. 夹具与测试桩"
C_SRC="$TMP/fixture-main.c"
cat > "$C_SRC" <<'CSRC'
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "version") == 0) { printf("vd-engine 0.4.0\n"); return 0; }
    if (argc > 1 && strcmp(argv[1], "status") == 0) { printf("phase=stopped\n"); return 0; }
    return 0;
}
CSRC

build_app_fixture() {
  # build_app_fixture <dest> <version> <bundle_id> <runtime yes|no> <daemon_identifier>
  dest="$1"; ver="$2"; bid="$3"; runtime="$4"; daemon_id="$5"
  /bin/mkdir -p "$dest/Contents/MacOS" "$dest/Contents/Resources/Gate"
  /usr/bin/clang -O2 "$C_SRC" -o "$dest/Contents/MacOS/ClamAwake" || return 1
  /bin/cp "$dest/Contents/MacOS/ClamAwake" "$dest/Contents/Resources/vd-engine" || return 1
  /bin/cp "$dest/Contents/MacOS/ClamAwake" "$dest/Contents/Resources/Gate/com.clamawake.gate" || return 1
  /bin/cp "$GATE_SERVICE" "$dest/Contents/Resources/Gate/gate-service.sh" || return 1
  /bin/chmod 755 "$dest/Contents/Resources/vd-engine" "$dest/Contents/Resources/Gate/com.clamawake.gate" "$dest/Contents/Resources/Gate/gate-service.sh"
  cat > "$dest/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleExecutable</key><string>ClamAwake</string>
<key>CFBundleIdentifier</key><string>$bid</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>ClamAwake</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$ver</string>
<key>CFBundleVersion</key><string>12</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict>
</plist>
PL
  if [ "$runtime" = "yes" ]; then
    /usr/bin/codesign --force --sign - --options runtime "$dest/Contents/Resources/vd-engine" >/dev/null 2>&1 || return 1
    /usr/bin/codesign --force --sign - --options runtime --identifier "$daemon_id" "$dest/Contents/Resources/Gate/com.clamawake.gate" >/dev/null 2>&1 || return 1
    /usr/bin/codesign --force --sign - --options runtime "$dest" >/dev/null 2>&1 || return 1
  else
    /usr/bin/codesign --force --sign - "$dest/Contents/Resources/vd-engine" >/dev/null 2>&1 || return 1
    /usr/bin/codesign --force --sign - --identifier "$daemon_id" "$dest/Contents/Resources/Gate/com.clamawake.gate" >/dev/null 2>&1 || return 1
    /usr/bin/codesign --force --sign - "$dest" >/dev/null 2>&1 || return 1
  fi
  return 0
}

APPS="$TMP/apps"
mkdir -p "$APPS"
APP_GOOD="$APPS/Good.app"
build_app_fixture "$APP_GOOD" "0.4.0" "com.clamawake.app" yes "com.clamawake.gate" || die "构建 Good.app 夹具失败"
APP_OLD="$APPS/Old.app"
build_app_fixture "$APP_OLD" "0.3.11" "com.clamawake.app" yes "com.clamawake.gate" || die "构建 Old.app 夹具失败"
APP_NOTCLAM="$APPS/NotClam.app"
build_app_fixture "$APP_NOTCLAM" "0.4.0" "com.example.other" yes "com.clamawake.gate" || die "构建 NotClam.app 夹具失败"
APP_BADVER="$APPS/BadVersion.app"
build_app_fixture "$APP_BADVER" "0.3.11" "com.clamawake.app" yes "com.clamawake.gate" || die "构建 BadVersion.app 夹具失败"
APP_BADDAEMON="$APPS/BadDaemon.app"
build_app_fixture "$APP_BADDAEMON" "0.4.0" "com.clamawake.app" yes "com.evil.gate" || die "构建 BadDaemon.app 夹具失败"
APP_NORUNTIME="$APPS/NoRuntime.app"
/bin/cp -R "$APP_GOOD" "$APP_NORUNTIME" || die "拷贝 NoRuntime 夹具失败"
/usr/bin/codesign --force --sign - "$APP_NORUNTIME/Contents/Resources/vd-engine" >/dev/null 2>&1 || die "重签 NoRuntime vd-engine 失败"
/usr/bin/codesign --force --sign - --identifier com.clamawake.gate "$APP_NORUNTIME/Contents/Resources/Gate/com.clamawake.gate" >/dev/null 2>&1 || die "重签 NoRuntime daemon 失败"
/usr/bin/codesign --force --sign - "$APP_NORUNTIME" >/dev/null 2>&1 || die "重签 NoRuntime App 失败"
APP_TAMPERED="$APPS/Tampered.app"
/bin/cp -R "$APP_GOOD" "$APP_TAMPERED" || die "拷贝 Tampered 夹具失败"
printf 'x' >> "$APP_TAMPERED/Contents/MacOS/ClamAwake"

APP_CDHASH=$(cdhash "$APP_GOOD")
DAEMON_CDHASH=$(cdhash "$APP_GOOD/Contents/Resources/Gate/com.clamawake.gate")
OLD_CDHASH=$(cdhash "$APP_OLD")
check_match "$APP_CDHASH" '^[0-9a-f]{40}$' "夹具：Good.app CDHash 可解析"
check_match "$DAEMON_CDHASH" '^[0-9a-f]{40}$' "夹具：daemon CDHash 可解析"
check_ne "$APP_CDHASH" "$OLD_CDHASH" "夹具：新/旧 App CDHash 不同"
/usr/bin/codesign --verify --deep --strict --all-architectures "$APP_GOOD" >/dev/null 2>&1; check_eq "$?" "0" "夹具：Good.app 签名自检通过"
/usr/bin/codesign --verify --deep --strict --all-architectures "$APP_TAMPERED" >/dev/null 2>&1; check_ne "$?" "0" "夹具：Tampered.app 确实被篡改（签名校验失败）"

# ---- gate-service.sh 测试桩（$TMP/stubbin；每个 root 复制一份） ----
STUBBIN="$TMP/stubbin"
mkdir -p "$STUBBIN"
cat > "$STUBBIN/pmset" <<'STUB'
#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$ROOT/state"; LOG="$ROOT/log"
mkdir -p "$STATE" "$LOG"
printf 'pmset %s\n' "$*" >> "$LOG/order.log"
if [ "$1" = "-g" ]; then
  v="$(cat "$STATE/sleep_disabled" 2>/dev/null || echo 0)"
  printf ' SleepDisabled\t\t%s\n' "$v"
  exit 0
fi
if [ "$1" = "-a" ] && [ "$2" = "disablesleep" ]; then
  if [ -f "$STATE/pmset_fail" ]; then echo "pmset: simulated failure" >&2; exit 1; fi
  if [ -f "$STATE/pmset_stuck" ]; then v=1; else v="$3"; fi
  printf '%s\n' "$v" > "$STATE/sleep_disabled"
  exit 0
fi
exit 2
STUB
cat > "$STUBBIN/launchctl" <<'STUB'
#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$ROOT/state"; LOG="$ROOT/log"
mkdir -p "$STATE" "$LOG"
printf 'launchctl %s\n' "$*" >> "$LOG/order.log"
case "$1" in
  asuser) shift 2; exec "$@" ;;
  print)
    if [ -f "$STATE/job_loaded" ]; then echo "service state = running"; exit 0; fi
    echo "Could not find service" >&2; exit 1 ;;
  bootout)
    [ -f "$STATE/bootout_stuck" ] && exit 0
    rm -f "$STATE/job_loaded"; exit 0 ;;
  bootstrap)
    if [ -f "$STATE/bootstrap_fail" ]; then echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; fi
    plist="$3"
    if [ -z "$plist" ] || [ ! -f "$plist" ]; then echo "missing plist: $plist" >&2; exit 1; fi
    /usr/bin/plutil -lint "$plist" >/dev/null 2>&1 || { echo "bad plist" >&2; exit 1; }
    touch "$STATE/job_loaded"
    printf 'bootstrap_snapshot daemon=%s plist=%s pin=%s state=%s support_dir=%s log_dir=%s\n' \
      "$([ -f "$ROOT/Library/PrivilegedHelperTools/com.clamawake.gate" ] && echo 1 || echo 0)" \
      "$([ -f "$ROOT/Library/LaunchDaemons/com.clamawake.gate.plist" ] && echo 1 || echo 0)" \
      "$([ -f "$ROOT/Library/Application Support/ClamAwakeGate/pin.plist" ] && echo 1 || echo 0)" \
      "$([ -f "$ROOT/Library/Application Support/ClamAwakeGate/state.plist" ] && echo 1 || echo 0)" \
      "$([ -d "$ROOT/Library/Application Support/ClamAwakeGate" ] && echo 1 || echo 0)" \
      "$([ -d "$ROOT/Library/Logs/ClamAwakeGate" ] && echo 1 || echo 0)" >> "$LOG/snapshots.log"
    if [ -f "$STATE/gate_on_at_bootstrap" ]; then printf '1\n' > "$STATE/sleep_disabled"; fi
    exit 0 ;;
  enable) exit 0 ;;
  *) exit 0 ;;
esac
STUB
cat > "$STUBBIN/osascript" <<'STUB'
#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$ROOT/state"; LOG="$ROOT/log"
mkdir -p "$STATE" "$LOG"
printf 'osascript %s\n' "$*" >> "$LOG/order.log"
if [ -f "$STATE/app_ignore_quit" ]; then exit 0; fi
rm -f "$STATE/app_running"
exit 0
STUB
cat > "$STUBBIN/pgrep" <<'STUB'
#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$ROOT/state/app_running" ]
STUB
cat > "$STUBBIN/pkill" <<'STUB'
#!/bin/bash
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE="$ROOT/state"; LOG="$ROOT/log"
mkdir -p "$STATE" "$LOG"
printf 'pkill %s\n' "$*" >> "$LOG/order.log"
case " $* " in
  *" -KILL "*) [ -f "$STATE/app_unstoppable" ] && exit 0; rm -f "$STATE/app_running" ;;
  *" -TERM "*) [ -f "$STATE/app_ignore_term" ] && exit 0; [ -f "$STATE/app_unstoppable" ] && exit 0; rm -f "$STATE/app_running" ;;
esac
exit 0
STUB
chmod 755 "$STUBBIN/"*

new_root() {
  r="$TMP/$1"
  /bin/mkdir -p "$r/bin" "$r/state" "$r/log"
  /bin/cp "$STUBBIN/"* "$r/bin/"
  /bin/chmod 755 "$r/bin/"*
  printf '%s' "$r"
}
order_idx() {
  n=$(grep -nF -- "$2" "$1/log/order.log" 2>/dev/null | head -n 1 | cut -d: -f1)
  if [ -z "$n" ]; then n=0; fi
  printf '%s' "$n"
}
order_idx_last() {
  n=$(grep -nF -- "$2" "$1/log/order.log" 2>/dev/null | tail -n 1 | cut -d: -f1)
  if [ -z "$n" ]; then n=0; fi
  printf '%s' "$n"
}
order_has() { grep -qF -- "$2" "$1/log/order.log" 2>/dev/null; }
order_count() { grep -cF -- "$2" "$1/log/order.log" 2>/dev/null || true; }

# ---- install.sh PATH 桩（$TMP/istubbin） ----
ISTUB="$TMP/istubbin"
mkdir -p "$ISTUB"
cat > "$ISTUB/defaults" <<'STUB'
#!/bin/bash
D="$STUB_STATE/defaults"; mkdir -p "$D"
printf 'defaults %s\n' "$*" >> "$STUB_LOG/defaults.log"
cmd="$1"; domain="$2"; key="$3"
case "$cmd" in
  read) f="$D/$domain.$key"; [ -f "$f" ] && cat "$f" || exit 1 ;;
  delete) rm -f "$D/$domain.$key" 2>/dev/null; exit 0 ;;
  write)
    val="$4"
    case "$val" in
      -bool)
        val="$5"
        case "$val" in true|TRUE|YES|1) val=1 ;; *) val=0 ;; esac ;;
      -int|-float|-string) val="$5" ;;
    esac
    printf '%s' "$val" > "$D/$domain.$key" ;;
  *) exit 0 ;;
esac
STUB
cat > "$ISTUB/osascript" <<'STUB'
#!/bin/bash
printf 'osascript arg1=%s\n' "$1" >> "$STUB_LOG/osascript.log"
printf 'osascript arg2=%s\n' "$2" >> "$STUB_LOG/osascript.log"
echo x >> "$STUB_STATE/osascript.calls"
mode="$(cat "$STUB_STATE/osascript.mode" 2>/dev/null || echo ok)"
case "$mode" in
  cancel) echo "execution error: User canceled. (-128)" >&2; exit 1 ;;
  authfail) echo "execution error: The administrator user name or password was incorrect. (-60005)" >&2; exit 1 ;;
  fail) echo "0:49: execution error: The command exited with a non-zero status. (23)" >&2; exit 1 ;;
  e2e)
    printf '%s' "$2" | sed -e 's/^do shell script "//' -e 's/" with administrator privileges with prompt .*$//' -e 's/\\"/"/g' > "$STUB_STATE/e2e_cmd.sh"
    /bin/sh "$STUB_STATE/e2e_cmd.sh" > "$STUB_STATE/e2e_out" 2> "$STUB_STATE/e2e_err"
    e2e_rc=$?
    cat "$STUB_STATE/e2e_out"
    if [ "$e2e_rc" -ne 0 ]; then
      cat "$STUB_STATE/e2e_err" >&2
      echo "0:49: execution error: $(tail -n 1 "$STUB_STATE/e2e_err") ($e2e_rc)" >&2
    fi
    if [ "$e2e_rc" -eq 0 ] && [ -n "$STUB_AFTER_STATUS" ] && [ -f "$STUB_AFTER_STATUS" ] && [ -n "$FAKE_STATUS_FILE" ]; then cp "$STUB_AFTER_STATUS" "$FAKE_STATUS_FILE"; fi
    exit "$e2e_rc" ;;
  *)
    if [ -n "$STUB_AFTER_STATUS" ] && [ -f "$STUB_AFTER_STATUS" ] && [ -n "$FAKE_STATUS_FILE" ]; then cp "$STUB_AFTER_STATUS" "$FAKE_STATUS_FILE"; fi
    if [ -f "$STUB_STATE/uninstall_sim" ]; then
      sysroot="$(cat "$STUB_STATE/uninstall_sim")"
      if [ ! -f "$STUB_STATE/uninstall_leftover" ]; then
        rm -f "$sysroot/Library/LaunchDaemons/com.clamawake.gate.plist" "$sysroot/Library/PrivilegedHelperTools/com.clamawake.gate"
        rm -rf "$sysroot/Library/Application Support/ClamAwakeGate" "$sysroot/Library/Logs/ClamAwakeGate"
      fi
    fi
    if [ -f "$STUB_STATE/root_out" ]; then
      cat "$STUB_STATE/root_out"
    else
      echo "gate_install=ok version=0.4.0 daemon=0000000000000000000000000000000000000000 protocol=1 install_mode=install.sh resume_desired=0"
    fi
    exit 0 ;;
esac
STUB
cat > "$ISTUB/hdiutil" <<'STUB'
#!/bin/bash
printf 'hdiutil %s\n' "$*" >> "$STUB_LOG/hdiutil.log"
case "$1" in
  attach)
    shift
    mnt=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -mountpoint) mnt="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    [ -n "$mnt" ] || { echo "hdiutil stub: missing -mountpoint" >&2; exit 1; }
    mkdir -p "$mnt"
    if [ -d "$STUB_STAGE_APP" ]; then cp -R "$STUB_STAGE_APP" "$mnt/ClamAwake.app"; else mkdir -p "$mnt/ClamAwake.app"; fi
    echo "mounted at $mnt" ;;
  detach) exit 0 ;;
  *) exit 0 ;;
esac
STUB
cat > "$ISTUB/curl" <<'STUB'
#!/bin/bash
printf 'curl %s\n' "$*" >> "$STUB_LOG/curl.log"
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$out" ] || exit 1
printf 'dmg-stub\n' > "$out"
STUB
cat > "$ISTUB/open" <<'STUB'
#!/bin/bash
printf 'open %s\n' "$*" >> "$STUB_LOG/open.log"
STUB
cat > "$ISTUB/pgrep" <<'STUB'
#!/bin/bash
[ -f "$STUB_STATE/app_running" ]
STUB
cat > "$ISTUB/pkill" <<'STUB'
#!/bin/bash
printf 'pkill %s\n' "$*" >> "$STUB_LOG/pkill.log"
case " $* " in
  *" -KILL "*) [ -f "$STUB_STATE/app_unstoppable" ] && exit 0; rm -f "$STUB_STATE/app_running" ;;
  *" -TERM "*) [ -f "$STUB_STATE/app_ignore_term" ] && exit 0; rm -f "$STUB_STATE/app_running" ;;
esac
exit 0
STUB
cat > "$ISTUB/sleep" <<'STUB'
#!/bin/bash
printf 'sleep %s\n' "$*" >> "$STUB_LOG/sleep.log"
/bin/sleep 0.01
STUB
chmod 755 "$ISTUB/"*
ok "夹具与测试桩就绪"

# 带空格路径的 staged App（保持签名）
STAGED_SPACE="$TMP/stage dir/ClamAwake.app"
/bin/mkdir -p "$TMP/stage dir"
/bin/cp -R "$APP_GOOD" "$STAGED_SPACE" || die "拷贝带空格 staged App 失败"

gs_run() {
  r="$1"; shift
  run_cap /bin/bash "$GATE_SERVICE" --test-root "$r" "$@"
}

section "2. gate-service.sh install（in-app）"
write_state_plist() {
  # write_state_plist <file> <owned true|false> <desired true|false> [garbage]
  sw_f="$1"; sw_o="$2"; sw_d="$3"; sw_mode="${4:-}"
  mkdir -p "$(/usr/bin/dirname "$sw_f")"
  if [ "$sw_mode" = "garbage" ]; then
    printf 'not a plist\n' > "$sw_f"
    return 0
  fi
  cat > "$sw_f" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>gate_owned</key><$sw_o/><key>desired</key><$sw_d/><key>updated_at</key><string>2026-12-29T00:00:00Z</string></dict></plist>
PL
}
staging_leftovers() {
  /usr/bin/find "$1/tmp" -maxdepth 1 -mindepth 1 -name 'clamawake-gate.*' 2>/dev/null | wc -l | tr -d ' '
}

R1="$(new_root "gs-fresh space")"
gs_run "$R1" install --in-app --app "$STAGED_SPACE" --desired 0
check_rc 0 "install 新装 rc=0（root/App 路径含空格）"
check_contains "$CAP_OUT" "gate_install=ok version=0.4.0" "install 输出 gate_install=ok version=0.4.0"
check_contains "$CAP_OUT" "daemon=$DAEMON_CDHASH" "install 输出 daemon CDHash"
check_contains "$CAP_OUT" "protocol=1" "install 输出 protocol=1"
check_contains "$CAP_OUT" "install_mode=in-app" "install 输出 install_mode=in-app"
check_contains "$CAP_OUT" "resume_desired=0" "install 旧 state 缺失 → 输出 resume_desired=0（I-2）"
check_eq "$CAP_ERR" "" "install 成功无 stderr"
D1="$R1/Library/PrivilegedHelperTools/com.clamawake.gate"
P1="$R1/Library/LaunchDaemons/com.clamawake.gate.plist"
PIN1="$R1/Library/Application Support/ClamAwakeGate/pin.plist"
ST1="$R1/Library/Application Support/ClamAwakeGate/state.plist"
LD1="$R1/Library/Logs/ClamAwakeGate"
check_exists "$D1" "daemon 落盘"
check_exists "$P1" "plist 落盘"
check_exists "$PIN1" "pin 落盘"
check_exists "$ST1" "state 落盘"
check_exists "$LD1" "日志目录创建"
check_mode "$D1" "755" "daemon 权限 755"
check_mode "$P1" "644" "plist 权限 644"
check_mode "$PIN1" "644" "pin 权限 644"
check_mode "$ST1" "644" "state 权限 644"
check_mode "$R1/Library/PrivilegedHelperTools" "755" "helper 目录权限 755"
check_mode "$R1/Library/Application Support/ClamAwakeGate" "755" "support 目录权限 755"
check_mode "$LD1" "755" "log 目录权限 755"
check_eq "$(file_hash "$D1")" "$(file_hash "$APP_GOOD/Contents/Resources/Gate/com.clamawake.gate")" "daemon 内容与 App 内载荷一致"
check_eq "$(cdhash "$D1")" "$DAEMON_CDHASH" "已安装 daemon CDHash == 载荷 CDHash"
check_eq "$(pb "$PIN1" protocol_version)" "1" "pin.protocol_version=1"
check_eq "$(pb "$PIN1" client_identifier)" "com.clamawake.app" "pin.client_identifier"
check_eq "$(pb "$PIN1" client_cdhash)" "$APP_CDHASH" "pin.client_cdhash == App CDHash"
check_eq "$(pb "$PIN1" client_path)" "$STAGED_SPACE/Contents/MacOS/ClamAwake" "pin.client_path 记录 App 主可执行体路径"
check_eq "$(pb "$PIN1" client_version)" "0.4.0" "pin.client_version=0.4.0"
check_eq "$(pb "$PIN1" daemon_identifier)" "com.clamawake.gate" "pin.daemon_identifier"
check_eq "$(pb "$PIN1" daemon_cdhash)" "$DAEMON_CDHASH" "pin.daemon_cdhash == daemon CDHash"
check_eq "$(pb "$PIN1" daemon_version)" "0.4.0" "pin.daemon_version=0.4.0"
check_match "$(pb "$PIN1" installed_at)" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "pin.installed_at 为 ISO8601 UTC"
check_match "$(pb "$PIN1" install_id)" '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$' "pin.install_id 为 UUID"
check_eq "$(pb "$PIN1" install_mode)" "in-app" "pin.install_mode=in-app"
/usr/bin/plutil -lint "$PIN1" >/dev/null 2>&1; check_eq "$?" "0" "pin.plist 通过 plutil -lint"
check_eq "$(pb "$ST1" gate_owned)" "false" "state.gate_owned=false"
check_eq "$(pb "$ST1" desired)" "false" "state.desired=false（旧 state 缺失）"
check_match "$(pb "$ST1" updated_at)" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "state.updated_at 为 ISO8601 UTC"
/usr/bin/plutil -lint "$ST1" >/dev/null 2>&1; check_eq "$?" "0" "state.plist 通过 plutil -lint"
check_eq "$(pb "$P1" Label)" "com.clamawake.gate" "plist.Label"
check_eq "$(pb "$P1" Program)" "/Library/PrivilegedHelperTools/com.clamawake.gate" "plist.Program 为生产绝对路径"
check_eq "$(pb "$P1" UserName)" "root" "plist.UserName=root"
check_eq "$(pb "$P1" RunAtLoad)" "true" "plist.RunAtLoad=true"
check_eq "$(pb "$P1" KeepAlive:SuccessfulExit)" "false" "plist.KeepAlive.SuccessfulExit=false"
check_eq "$(pb "$P1" MachServices:com.clamawake.gate)" "true" "plist.MachServices.com.clamawake.gate=true"
check_eq "$(pb "$P1" ExitTimeOut)" "10" "plist.ExitTimeOut=10"
check_eq "$(pb "$P1" ProcessType)" "Standard" "plist.ProcessType=Standard"
check_eq "$(pb "$P1" StandardOutPath)" "/Library/Logs/ClamAwakeGate/stdio.log" "plist.StandardOutPath 生产路径"
check_eq "$(pb "$P1" StandardErrorPath)" "/Library/Logs/ClamAwakeGate/stdio.log" "plist.StandardErrorPath 生产路径"
check_eq "$(pb "$P1" AssociatedBundleIdentifiers:0)" "com.clamawake.app" "plist.AssociatedBundleIdentifiers[0]"
check_match "$(cat "$R1/log/snapshots.log" 2>/dev/null || true)" 'bootstrap_snapshot daemon=1 plist=1 pin=1 state=1 support_dir=1 log_dir=1' "bootstrap 时 daemon/plist/pin/state/目录均已就位（先写文件后启动）"
BOOTOUT_IDX=$(order_idx "$R1" "launchctl bootout system/com.clamawake.gate")
BOOTSTRAP_IDX=$(order_idx "$R1" "launchctl bootstrap system")
if [ "$BOOTOUT_IDX" -gt 0 ] && [ "$BOOTSTRAP_IDX" -gt "$BOOTOUT_IDX" ]; then ok "顺序：bootout 旧 daemon → bootstrap 新 daemon（$BOOTOUT_IDX < ${BOOTSTRAP_IDX}）"; else bad "顺序：bootout($BOOTOUT_IDX) 应先于 bootstrap($BOOTSTRAP_IDX)"; fi
if order_has "$R1" "pmset -a"; then bad "未要求撤闸时不得调用 pmset 写"; else ok "未要求撤闸时未调用 pmset 写"; fi
check_mode "$R1/tmp" "700" "root 暂存父目录 <test-root>/tmp 权限 700"
check_eq "$(staging_leftovers "$R1")" "0" "install 后 root 随机暂存目录已清理（I-3）"
gs_run "$R1" verify --app "$STAGED_SPACE"
check_rc 0 "verify 新装通过"
check_contains "$CAP_OUT" "gate_verify=ok version=0.4.0 app_cdhash=$APP_CDHASH daemon_cdhash=$DAEMON_CDHASH" "verify 输出 app/daemon CDHash"

# --desired 1 不被信任：旧 root state 缺失时仍 desired=false / resume_desired=0
R2A="$(new_root "gs-desired-ignored")"
gs_run "$R2A" install --in-app --app "$APP_GOOD" --desired 1 --resume-desired 1 --was-gate-on 1
check_rc 0 "install 带旧式 --desired 1/--resume-desired 1/--was-gate-on 1 rc=0"
check_eq "$(pb "$R2A/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "旧 state 缺失时 --desired 1 被忽略 → desired=false（I-2）"
check_contains "$CAP_OUT" "resume_desired=0" "--desired/--resume-desired 被忽略 → 输出 resume_desired=0（I-2）"
if order_has "$R2A" "pmset -a"; then bad "pmset=0 且旧 state 无 → 即使传 --was-gate-on 1 也不写 pmset"; else ok "忽略 --was-gate-on 1：pmset=0 不撤闸"; fi

# 旧 root state 有效且 desired=true+gate_owned=true（经授权活跃持有）→ resume_desired=1；先撤闸再重装
R2="$(new_root "gs-desired-active")"
mkdir -p "$R2/Library/Application Support/ClamAwakeGate"
write_state_plist "$R2/Library/Application Support/ClamAwakeGate/state.plist" true true
printf '1\n' > "$R2/state/sleep_disabled"
gs_run "$R2" install --in-app --app "$APP_GOOD" --desired 0
check_rc 0 "install（旧 state desired=true+owned=true）rc=0"
check_eq "$(pb "$R2/Library/Application Support/ClamAwakeGate/state.plist" desired)" "true" "旧 state desired=true+owned=true → 新 state.desired=true（I-2）"
check_contains "$CAP_OUT" "resume_desired=1" "输出 resume_desired=1（I-2）"
check_eq "$(cat "$R2/state/sleep_disabled")" "0" "旧 state owned=true → 安装前先撤闸（pmset 0）"
gs_run "$R2" verify --app "$APP_GOOD"; check_rc 0 "旧 state 活跃持有重装后 verify 通过"
R2_PIN="$R2/Library/Application Support/ClamAwakeGate/pin.plist"
R2_PIN_HASH1=$(file_hash "$R2_PIN")
# 重跑：此时旧 state 为 owned=false（安装写入），desired=true 但无活跃持有 → resume_desired=0
gs_run "$R2" install --in-app --app "$APP_GOOD" --desired 0
check_rc 0 "重复 install（幂等重跑）rc=0"
check_eq "$(pb "$R2/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "重装时旧 state desired=true 但 owned=false（无活跃持有）→ desired=false（I-2）"
check_contains "$CAP_OUT" "resume_desired=0" "重装输出 resume_desired=0"
check_ne "$(file_hash "$R2_PIN")" "$R2_PIN_HASH1" "重装重写 pin（新 install_id/installed_at）"
check_eq "$(order_count "$R2" "launchctl bootstrap system")" "2" "重跑产生第二次 bootstrap"
check_eq "$(staging_leftovers "$R2")" "0" "重装后无暂存目录残留（I-3）"

# 旧 state desired=true 但 owned=false（无活跃持有）→ resume_desired=0
R2B="$(new_root "gs-desired-stale")"
mkdir -p "$R2B/Library/Application Support/ClamAwakeGate"
write_state_plist "$R2B/Library/Application Support/ClamAwakeGate/state.plist" false true
printf '0\n' > "$R2B/state/sleep_disabled"
gs_run "$R2B" install --in-app --app "$APP_GOOD"
check_rc 0 "旧 state desired=true owned=false 的 install rc=0"
check_eq "$(pb "$R2B/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "旧 state owned=false → 不接续 desired（I-2）"
check_contains "$CAP_OUT" "resume_desired=0" "输出 resume_desired=0（无活跃持有）"
if order_has "$R2B" "pmset -a"; then bad "owned=false 且 pmset=0 不应写 pmset"; else ok "无活跃持有/闸已 0：不写 pmset"; fi

# state 损坏：按 owned（安全方向先撤闸）+ desired=false；resume_desired=0
R2C="$(new_root "gs-state-corrupt")"
mkdir -p "$R2C/Library/Application Support/ClamAwakeGate"
write_state_plist "$R2C/Library/Application Support/ClamAwakeGate/state.plist" true true garbage
printf '1\n' > "$R2C/state/sleep_disabled"
gs_run "$R2C" install --in-app --app "$APP_GOOD"
check_rc 0 "state 损坏的 install rc=0"
check_eq "$(cat "$R2C/state/sleep_disabled")" "0" "state 损坏 → 按 owned 先撤闸（I-2/I-4）"
check_eq "$(pb "$R2C/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "state 损坏 → desired=false"
check_contains "$CAP_OUT" "resume_desired=0" "state 损坏 → resume_desired=0"

# 旧 daemon/state 活跃持有 + old pmset=1：先 pmset 0 → bootout 旧 → 写文件 → bootstrap 新
R3="$(new_root "gs-was-on")"
mkdir -p "$R3/Library/PrivilegedHelperTools" "$R3/Library/LaunchDaemons" "$R3/Library/Application Support/ClamAwakeGate"
printf 'OLD-DAEMON' > "$R3/Library/PrivilegedHelperTools/com.clamawake.gate"
printf 'OLD-PLIST' > "$R3/Library/LaunchDaemons/com.clamawake.gate.plist"
printf 'OLD-PIN' > "$R3/Library/Application Support/ClamAwakeGate/pin.plist"
write_state_plist "$R3/Library/Application Support/ClamAwakeGate/state.plist" true true
touch "$R3/state/job_loaded"
printf '1\n' > "$R3/state/sleep_disabled"
gs_run "$R3" install --in-app --app "$APP_GOOD"
check_rc 0 "install（旧 daemon/state owned + pmset=1）rc=0"
PMSET_IDX=$(order_idx "$R3" "pmset -a disablesleep 0")
BOOTOUT3=$(order_idx "$R3" "launchctl bootout system/com.clamawake.gate")
BOOTSTRAP3=$(order_idx "$R3" "launchctl bootstrap system")
check_eq "$(cat "$R3/state/sleep_disabled")" "0" "实际 pmset=1 → 先撤闸置 0（I-4）"
if [ "$PMSET_IDX" -gt 0 ] && [ "$BOOTOUT3" -gt "$PMSET_IDX" ]; then ok "顺序：先 pmset 0，再 bootout 旧 daemon（$PMSET_IDX < ${BOOTOUT3}）"; else bad "顺序：pmset($PMSET_IDX) 应先于 bootout($BOOTOUT3)"; fi
if [ "$BOOTSTRAP3" -gt "$BOOTOUT3" ] && [ "$BOOTOUT3" -gt 0 ]; then ok "顺序：bootout 旧 → bootstrap 新（$BOOTOUT3 < ${BOOTSTRAP3}）"; else bad "顺序：bootout($BOOTOUT3) 应先于 bootstrap($BOOTSTRAP3)"; fi
check_match "$(cat "$R3/log/snapshots.log" 2>/dev/null || true)" 'bootstrap_snapshot daemon=1 plist=1 pin=1 state=1 support_dir=1 log_dir=1' "bootstrap 时新文件均已就位"
check_eq "$(cdhash "$R3/Library/PrivilegedHelperTools/com.clamawake.gate")" "$DAEMON_CDHASH" "旧 daemon 已被新载荷替换"
check_eq "$(pb "$R3/Library/Application Support/ClamAwakeGate/state.plist" desired)" "true" "旧 state desired=true+owned=true → 新 desired=true"
check_contains "$CAP_OUT" "resume_desired=1" "输出 resume_desired=1"
check_eq "$(pb "$R3/Library/Application Support/ClamAwakeGate/state.plist" gate_owned)" "false" "安装后 state.gate_owned=false"
check_eq "$(pb "$R3/Library/LaunchDaemons/com.clamawake.gate.plist" RunAtLoad)" "true" "旧 plist 已被新 plist 替换"

# pmset=1 + 无 state + 无旧 daemon：install 也须撤闸到 0（I-4：不依赖 --was-gate-on）
R3B="$(new_root "gs-pmset-residual-install")"
printf '1\n' > "$R3B/state/sleep_disabled"
gs_run "$R3B" install --in-app --app "$APP_GOOD"
check_rc 0 "旧 state 缺失 + pmset=1 的 install rc=0"
check_eq "$(cat "$R3B/state/sleep_disabled")" "0" "I-4：旧 state 缺失且 pmset=1 → install 撤闸到 0"
check_eq "$(pb "$R3B/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "残留闸场景 desired=false"
check_contains "$CAP_OUT" "resume_desired=0" "残留闸场景 resume_desired=0"

# pmset 写失败 → exit 21，旧 daemon/文件完全不动，不 bootout
R4="$(new_root "gs-pmset-fail")"
mkdir -p "$R4/Library/PrivilegedHelperTools" "$R4/Library/LaunchDaemons" "$R4/Library/Application Support/ClamAwakeGate"
printf 'OLD-DAEMON' > "$R4/Library/PrivilegedHelperTools/com.clamawake.gate"
printf 'OLD-PLIST' > "$R4/Library/LaunchDaemons/com.clamawake.gate.plist"
printf 'OLD-PIN' > "$R4/Library/Application Support/ClamAwakeGate/pin.plist"
write_state_plist "$R4/Library/Application Support/ClamAwakeGate/state.plist" true true
touch "$R4/state/job_loaded" "$R4/state/pmset_fail"
printf '1\n' > "$R4/state/sleep_disabled"
gs_run "$R4" install --in-app --app "$APP_GOOD"
check_rc 21 "pmset 0 失败 → exit 21"
check_contains "$CAP_ERR" "pmset" "pmset 失败有 stderr 诊断"
check_eq "$(cat "$R4/Library/PrivilegedHelperTools/com.clamawake.gate")" "OLD-DAEMON" "pmset 失败：旧 daemon 未被替换"
check_eq "$(cat "$R4/Library/LaunchDaemons/com.clamawake.gate.plist")" "OLD-PLIST" "pmset 失败：旧 plist 未被替换"
check_eq "$(cat "$R4/Library/Application Support/ClamAwakeGate/pin.plist")" "OLD-PIN" "pmset 失败：旧 pin 未动"
check_eq "$(pb "$R4/Library/Application Support/ClamAwakeGate/state.plist" gate_owned)" "true" "pmset 失败：旧 state 未动"
if order_has "$R4" "launchctl bootout"; then bad "pmset 失败时不得 bootout 旧 daemon"; else ok "pmset 失败时未动旧 daemon（无 bootout）"; fi
check_exists "$R4/state/job_loaded" "pmset 失败时旧 job 仍加载"

# pmset 写成功但核对不为 0（pmset_stuck）→ exit 21
R4B="$(new_root "gs-pmset-stuck")"
touch "$R4B/state/job_loaded" "$R4B/state/pmset_stuck"
printf '1\n' > "$R4B/state/sleep_disabled"
gs_run "$R4B" install --in-app --app "$APP_GOOD" --was-gate-on 0
check_rc 21 "pmset 0 后核对仍为 1 → exit 21"
check_contains "$CAP_ERR" "核对失败" "核对失败有诊断"
if order_has "$R4B" "launchctl bootout"; then bad "核对失败时不得 bootout 旧 daemon"; else ok "核对失败时未动旧 daemon"; fi

section "3. gate-service.sh 载荷拒绝（exit 20，不写系统目录）"
reject_case() {
  label="$1"; substr="$2"; shift 2
  RR="$(new_root "gs-reject-$label")"
  gs_run "$RR" "$@"
  check_rc 20 "拒绝[$label] → exit 20"
  check_contains "$CAP_ERR" "$substr" "拒绝[$label] stderr 含 [$substr]"
  check_not_exists "$RR/Library" "拒绝[$label] 未创建 Library 任何文件"
  if order_has "$RR" "launchctl"; then bad "拒绝[$label] 不应调用 launchctl"; else ok "拒绝[$label] 未调用 launchctl"; fi
  if order_has "$RR" "pmset"; then bad "拒绝[$label] 不应调用 pmset"; else ok "拒绝[$label] 未调用 pmset"; fi
  check_eq "$(staging_leftovers "$RR")" "0" "拒绝[$label] 暂存目录已清理（I-3）"
}
reject_case "tampered" "签名校验失败" install --in-app --app "$APP_TAMPERED"
reject_case "noruntime" "Hardened Runtime" install --in-app --app "$APP_NORUNTIME"
reject_case "wrongid" "CFBundleIdentifier" install --in-app --app "$APP_NOTCLAM"
reject_case "badversion" "CFBundleShortVersionString" install --in-app --app "$APP_BADVER"
reject_case "baddaemon" "daemon 载荷 Identifier" install --in-app --app "$APP_BADDAEMON"
LINK_APP="$TMP/apps/LinkToGood.app"
ln -sfn "$APP_GOOD" "$LINK_APP"
reject_case "symlink" "符号链接" install --in-app --app "$LINK_APP"
APP_NOGUARD="$APPS/NoGuard.app"
/bin/cp -R "$APP_GOOD" "$APP_NOGUARD"
/bin/rm -f "$APP_NOGUARD/Contents/Resources/Gate/com.clamawake.gate"
/usr/bin/codesign --force --sign - --options runtime "$APP_NOGUARD" >/dev/null 2>&1
reject_case "noguard" "缺少掌闸守护进程载荷" install --in-app --app "$APP_NOGUARD"
APP_NOSVC="$APPS/NoSvc.app"
/bin/cp -R "$APP_GOOD" "$APP_NOSVC"
/bin/rm -f "$APP_NOSVC/Contents/Resources/Gate/gate-service.sh"
/usr/bin/codesign --force --sign - --options runtime "$APP_NOSVC" >/dev/null 2>&1
reject_case "nosvc" "gate-service.sh" install --in-app --app "$APP_NOSVC"
R_ARG="$(new_root "gs-args")"
gs_run "$R_ARG" install --in-app; check_rc 2 "install 缺 --app → exit 2"
gs_run "$R_ARG" install --in-app --app "$APP_GOOD" --desired 2; check_rc 2 "--desired 非 0/1 → exit 2"
gs_run "$R_ARG" install --in-app --app "$APP_GOOD" --was-gate-on x; check_rc 2 "--was-gate-on 非 0/1 → exit 2"
gs_run "$R_ARG" install --in-app --app "$APP_GOOD" --resume-desired 2; check_rc 2 "--resume-desired 非 0/1 → exit 2"
gs_run "$R_ARG" bogus; check_rc 2 "未知子命令 → exit 2"
gs_run "$R_ARG" install --in-app --app "/nonexistent/ClamAwake.app"; check_rc 20 "不存在的 App → exit 20"
gs_run "$R_ARG" verify --app "$APP_GOOD"; check_rc 23 "verify 未安装 → exit 23（缺 plist）"
gs_run "$R_ARG" --bogus install; check_rc 2 "未知参数 → exit 2"
run_cap /bin/bash "$GATE_SERVICE" --test-root "$TMP/no-such-root" install --in-app --app "$APP_GOOD"
check_rc 2 "test-root 不存在 → exit 2"
run_cap /bin/bash "$GATE_SERVICE" --test-root "$TMP" install --in-app --app "$APP_GOOD"
check_rc 2 "test-root 缺 bin 桩 → exit 2"
run_cap /bin/bash "$GATE_SERVICE" --test-root / install --in-app --app "$APP_GOOD"
check_rc 2 "test-root=/ 被拒 → exit 2"

section "4. gate-service.sh verify 负向 / 安装后实际闸核对（I-4）"
R5="$(new_root "gs-verify-neg")"
gs_run "$R5" install --in-app --app "$APP_GOOD" --desired 0
check_rc 0 "verify 前置 install rc=0"
PIN5="$R5/Library/Application Support/ClamAwakeGate/pin.plist"
/usr/libexec/PlistBuddy -c "Set :client_cdhash 0000000000000000000000000000000000000000" "$PIN5"
gs_run "$R5" verify --app "$APP_GOOD"; check_rc 23 "pin.client_cdhash 不一致 → verify exit 23"
check_contains "$CAP_ERR" "pin.client_cdhash" "verify 指出 pin.client_cdhash"
gs_run "$R5" install --in-app --app "$APP_GOOD" --desired 0
check_rc 0 "重新 install 修复 pin"
printf 'x' >> "$R5/Library/PrivilegedHelperTools/com.clamawake.gate"
gs_run "$R5" verify --app "$APP_GOOD"; check_rc 20 "daemon 被篡改 → verify exit 20（载荷校验失败）"
gs_run "$R5" install --in-app --app "$APP_GOOD" --desired 0
/bin/rm -f "$R5/Library/LaunchDaemons/com.clamawake.gate.plist"
gs_run "$R5" verify --app "$APP_GOOD"; check_rc 23 "缺 plist → verify exit 23"
gs_run "$R5" install --in-app --app "$APP_GOOD" --desired 0
/bin/rm -f "$R5/Library/Application Support/ClamAwakeGate/state.plist"
gs_run "$R5" verify --app "$APP_GOOD"; check_rc 23 "缺 state → verify exit 23"
gs_run "$R5" install --in-app --app "$APP_GOOD" --desired 0
/usr/libexec/PlistBuddy -c "Set :RunAtLoad false" "$R5/Library/LaunchDaemons/com.clamawake.gate.plist"
gs_run "$R5" verify --app "$APP_GOOD"; check_rc 23 "plist.RunAtLoad 被改 → verify exit 23"

# verify_installation 核对实际 SleepDisabled：bootstrap 后闸变 1 → exit 23（I-4）
R5V="$(new_root "gs-verify-gate-on")"
mkdir -p "$R5V/Applications"
/bin/cp -R "$APP_OLD" "$R5V/Applications/ClamAwake.app"
touch "$R5V/state/gate_on_at_bootstrap"
printf '0\n' > "$R5V/state/sleep_disabled"
gs_run "$R5V" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 23 "bootstrap 后 SleepDisabled=1 → verify_installation exit 23（I-4）"
check_contains "$CAP_ERR" "SleepDisabled" "verify_installation 指出实际 SleepDisabled 不为 0"
check_eq "$(cat "$R5V/state/sleep_disabled")" "1" "（测试装置）bootstrap 钩子确实把假闸置 1"

section "5. gate-service.sh uninstall"
R6="$(new_root "gs-uninstall")"
gs_run "$R6" install --in-app --app "$APP_GOOD"
check_rc 0 "uninstall 前置 install rc=0"
printf '1\n' > "$R6/state/sleep_disabled"
touch "$R6/state/app_running"
write_state_plist "$R6/Library/Application Support/ClamAwakeGate/state.plist" true true
gs_run "$R6" uninstall --stop-app
check_rc 0 "uninstall rc=0"
check_contains "$CAP_OUT" "gate_uninstall=ok" "uninstall 输出 gate_uninstall=ok"
PMSET6=$(order_idx "$R6" "pmset -a disablesleep 0")
QUIT6=$(order_idx "$R6" 'osascript -e quit app "ClamAwake"')
BOOTOUT6=$(order_idx_last "$R6" "launchctl bootout system/com.clamawake.gate")
if [ "$PMSET6" -gt 0 ] && [ "$QUIT6" -gt "$PMSET6" ]; then ok "uninstall 顺序：先 pmset 0 再优雅停 App（$PMSET6 < ${QUIT6}）"; else bad "uninstall 顺序：pmset($PMSET6) 应先于 quit($QUIT6)"; fi
if [ "$QUIT6" -gt 0 ] && [ "$BOOTOUT6" -gt "$QUIT6" ]; then ok "uninstall 顺序：停 App 后 bootout daemon（$QUIT6 < ${BOOTOUT6}）"; else bad "uninstall 顺序：quit($QUIT6) 应先于 bootout($BOOTOUT6)"; fi
check_eq "$(cat "$R6/state/sleep_disabled")" "0" "uninstall 后闸为 0"
check_not_exists "$R6/state/app_running" "uninstall --stop-app 已停止 App"
check_not_exists "$R6/Library/LaunchDaemons/com.clamawake.gate.plist" "已删除 plist"
check_not_exists "$R6/Library/PrivilegedHelperTools/com.clamawake.gate" "已删除 daemon"
check_not_exists "$R6/Library/Application Support/ClamAwakeGate" "已删除 pin/state 目录（desired 消失）"
check_not_exists "$R6/Library/Logs/ClamAwakeGate" "已删除日志目录"
check_not_exists "$R6/state/job_loaded" "已 bootout daemon（job 卸载）"
gs_run "$R6" uninstall
check_rc 0 "uninstall 幂等重跑 rc=0"
check_eq "$(order_count "$R6" "pmset -a disablesleep 0")" "1" "第二次 uninstall 不再重复 pmset 写（闸已 0）"

R6B="$(new_root "gs-uninstall-termkill")"
gs_run "$R6B" install --in-app --app "$APP_GOOD"
check_rc 0 "TERM 兜底前置 install"
touch "$R6B/state/app_running" "$R6B/state/app_ignore_quit" "$R6B/state/app_unstoppable"
gs_run "$R6B" uninstall --stop-app
check_rc 21 "App 无法停止（quit/TERM/KILL 均无效）→ exit 21"
check_exists "$R6B/Library/PrivilegedHelperTools/com.clamawake.gate" "停 App 失败时不删除 daemon"
/bin/rm -f "$R6B/state/app_unstoppable"
gs_run "$R6B" uninstall --stop-app
check_rc 0 "KILL 兜底后 uninstall rc=0"
if order_has "$R6B" "pkill -TERM -f" && order_has "$R6B" "pkill -KILL -f"; then ok "App 不响应 quit 时升级 TERM → KILL（按路径锚定 -f）"; else bad "应记录 pkill -TERM -f 与 pkill -KILL -f"; fi
check_not_exists "$R6B/state/app_running" "TERM/KILL 后 App 停止"
check_not_exists "$R6B/Library/PrivilegedHelperTools/com.clamawake.gate" "最终删除 daemon"

# 旧 state owned=true 但 pmset=0 → 仍先撤闸（幂等 0）
R6C="$(new_root "gs-uninstall-state-owned")"
gs_run "$R6C" install --in-app --app "$APP_GOOD"
check_rc 0 "state-owned uninstall 前置 install"
write_state_plist "$R6C/Library/Application Support/ClamAwakeGate/state.plist" true true
gs_run "$R6C" uninstall
check_rc 0 "旧 state owned=true 的 uninstall rc=0"
if order_has "$R6C" "pmset -a disablesleep 0"; then ok "旧 state owned=true → uninstall 前撤闸"; else bad "旧 state owned=true 应撤闸"; fi
# 残留闸 pmset=1 且旧 state 缺失 → 也先撤闸（I-4 对齐）
R6E="$(new_root "gs-uninstall-residual-gate")"
gs_run "$R6E" install --in-app --app "$APP_GOOD"
check_rc 0 "residual-gate uninstall 前置 install"
printf '1\n' > "$R6E/state/sleep_disabled"
/bin/rm -f "$R6E/Library/Application Support/ClamAwakeGate/state.plist"
gs_run "$R6E" uninstall
check_rc 0 "旧 state 缺失 + pmset=1 的 uninstall rc=0"
check_eq "$(cat "$R6E/state/sleep_disabled")" "0" "残留闸（state 缺失）→ uninstall 撤闸到 0"
R6D="$(new_root "gs-uninstall-pmset-fail")"
gs_run "$R6D" install --in-app --app "$APP_GOOD"
check_rc 0 "uninstall pmset-fail 前置 install"
printf '1\n' > "$R6D/state/sleep_disabled"
touch "$R6D/state/pmset_fail"
write_state_plist "$R6D/Library/Application Support/ClamAwakeGate/state.plist" true true
gs_run "$R6D" uninstall
check_rc 21 "uninstall 时 pmset 0 失败 → exit 21"
check_exists "$R6D/Library/PrivilegedHelperTools/com.clamawake.gate" "撤闸失败时不删除 daemon"
check_exists "$R6D/Library/LaunchDaemons/com.clamawake.gate.plist" "撤闸失败时不删除 plist"

section "6. gate-service.sh replace"
R7="$(new_root "gs-replace")"
mkdir -p "$R7/Applications" "$R7/Library/PrivilegedHelperTools" "$R7/Library/LaunchDaemons" "$R7/Library/Application Support/ClamAwakeGate"
/bin/cp -R "$APP_OLD" "$R7/Applications/ClamAwake.app"
printf 'OLD-DAEMON' > "$R7/Library/PrivilegedHelperTools/com.clamawake.gate"
printf 'OLD-PLIST' > "$R7/Library/LaunchDaemons/com.clamawake.gate.plist"
printf 'OLD-PIN' > "$R7/Library/Application Support/ClamAwakeGate/pin.plist"
write_state_plist "$R7/Library/Application Support/ClamAwakeGate/state.plist" true true
touch "$R7/state/job_loaded" "$R7/state/app_running"
printf '1\n' > "$R7/state/sleep_disabled"
gs_run "$R7" replace --staged-app "$STAGED_SPACE" --target /Applications/ClamAwake.app
check_rc 0 "replace 完整换装 rc=0（staged/root 含空格；不带任何 0/1 授权参数）"
check_contains "$CAP_OUT" "gate_install=ok version=0.4.0" "replace 输出 gate_install=ok"
check_contains "$CAP_OUT" "install_mode=install.sh" "replace 输出 install_mode=install.sh"
check_contains "$CAP_OUT" "resume_desired=1" "旧 state desired=true+owned=true → replace 输出 resume_desired=1（I-2）"
TGT7="$R7/Applications/ClamAwake.app"
check_exists "$TGT7" "目标 App 就位"
check_eq "$(pb "$TGT7/Contents/Info.plist" CFBundleShortVersionString)" "0.4.0" "目标 App 版本升至 0.4.0"
check_eq "$(cdhash "$TGT7")" "$APP_CDHASH" "目标 App CDHash == staged 新 App CDHash（旧=${OLD_CDHASH}）"
PMSET7=$(order_idx "$R7" "pmset -a disablesleep 0")
QUIT7=$(order_idx "$R7" 'osascript -e quit app "ClamAwake"')
BOOTOUT7=$(order_idx "$R7" "launchctl bootout system/com.clamawake.gate")
BOOTSTRAP7=$(order_idx "$R7" "launchctl bootstrap system")
if [ "$PMSET7" -gt 0 ] && [ "$QUIT7" -gt "$PMSET7" ] && [ "$BOOTOUT7" -gt "$QUIT7" ] && [ "$BOOTSTRAP7" -gt "$BOOTOUT7" ]; then
  ok "replace 顺序：pmset 0 → 停旧 App → bootout 旧 daemon → bootstrap 新（$PMSET7<$QUIT7<$BOOTOUT7<${BOOTSTRAP7}）"
else
  bad "replace 顺序不符：pmset=$PMSET7 quit=$QUIT7 bootout=$BOOTOUT7 bootstrap=$BOOTSTRAP7"
fi
check_not_exists "$R7/state/app_running" "旧 App 已被优雅停止"
check_eq "$(/usr/bin/find "$R7/Applications" -maxdepth 1 -mindepth 1 | wc -l | tr -d ' ')" "1" "/Applications 下只有 ClamAwake.app（无 .new/.old 可预测临时物，I-3）"
check_eq "$(staging_leftovers "$R7")" "0" "replace 后 root 暂存目录已清理（I-3）"
check_eq "$(cat "$R7/state/sleep_disabled")" "0" "replace 后闸保持 0（由 App 自动 hold 恢复）"
PIN7="$R7/Library/Application Support/ClamAwakeGate/pin.plist"
ST7="$R7/Library/Application Support/ClamAwakeGate/state.plist"
check_eq "$(pb "$PIN7" client_cdhash)" "$APP_CDHASH" "pin.client_cdhash 用安装后目标 App 的 CDHash"
check_eq "$(pb "$PIN7" client_path)" "$TGT7/Contents/MacOS/ClamAwake" "pin.client_path 指向已安装目标"
check_eq "$(pb "$PIN7" install_mode)" "install.sh" "pin.install_mode=install.sh"
check_eq "$(pb "$PIN7" daemon_cdhash)" "$DAEMON_CDHASH" "pin.daemon_cdhash == 新 daemon CDHash"
check_eq "$(cdhash "$R7/Library/PrivilegedHelperTools/com.clamawake.gate")" "$DAEMON_CDHASH" "换位后 daemon 已替换为新载荷"
check_eq "$(pb "$ST7" desired)" "true" "旧 state 活跃持有 → replace 写 state.desired=true（I-2）"
check_eq "$(pb "$ST7" gate_owned)" "false" "replace 后 state.gate_owned=false"
check_match "$(cat "$R7/log/snapshots.log" 2>/dev/null || true)" 'bootstrap_snapshot daemon=1 plist=1 pin=1 state=1 support_dir=1 log_dir=1' "replace bootstrap 时文件均已就位"
check_exists "$R7/state/job_loaded" "新 daemon 已 bootstrap（job loaded）"
gs_run "$R7" verify --app "$TGT7"
check_rc 0 "replace 后 verify 通过"

# 旧 state desired=true 但 owned=false（无活跃持有）；即使传旧式 --resume-desired 1 也忽略 → desired=false
R8="$(new_root "gs-replace-desired0")"
mkdir -p "$R8/Applications" "$R8/Library/PrivilegedHelperTools" "$R8/Library/LaunchDaemons" "$R8/Library/Application Support/ClamAwakeGate"
/bin/cp -R "$APP_OLD" "$R8/Applications/ClamAwake.app"
printf 'OLD' > "$R8/Library/PrivilegedHelperTools/com.clamawake.gate"
write_state_plist "$R8/Library/Application Support/ClamAwakeGate/state.plist" false true
touch "$R8/state/job_loaded" "$R8/state/app_running"
printf '0\n' > "$R8/state/sleep_disabled"
gs_run "$R8" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app --resume-desired 1
check_rc 0 "replace（旧 state owned=false + 传 --resume-desired 1）rc=0"
check_eq "$(pb "$R8/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "忽略 --resume-desired 1：旧 state owned=false → desired=false（I-2）"
check_contains "$CAP_OUT" "resume_desired=0" "输出 resume_desired=0（I-2）"
if order_has "$R8" "pmset -a"; then bad "pmset=0 且 owned=false 不应写 pmset"; else ok "replace 未要求撤闸时不调用 pmset 写"; fi
check_not_exists "$R8/state/app_running" "replace 仍会停旧 App（即使闸 off）"
check_eq "$(cdhash "$R8/Applications/ClamAwake.app")" "$APP_CDHASH" "目标 App 已替换"

# replace pmset 失败 → exit 21；旧 App/daemon/状态完全不动
R9="$(new_root "gs-replace-pmset-fail")"
mkdir -p "$R9/Applications" "$R9/Library/PrivilegedHelperTools" "$R9/Library/LaunchDaemons" "$R9/Library/Application Support/ClamAwakeGate"
/bin/cp -R "$APP_OLD" "$R9/Applications/ClamAwake.app"
OLD_TARGET_HASH=$(app_fullhash "$R9/Applications/ClamAwake.app")
printf 'OLD-DAEMON' > "$R9/Library/PrivilegedHelperTools/com.clamawake.gate"
printf 'OLD-PLIST' > "$R9/Library/LaunchDaemons/com.clamawake.gate.plist"
printf 'OLD-PIN' > "$R9/Library/Application Support/ClamAwakeGate/pin.plist"
write_state_plist "$R9/Library/Application Support/ClamAwakeGate/state.plist" true true
touch "$R9/state/job_loaded" "$R9/state/app_running" "$R9/state/pmset_fail"
printf '1\n' > "$R9/state/sleep_disabled"
gs_run "$R9" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 21 "replace pmset 0 失败 → exit 21"
check_eq "$(app_fullhash "$R9/Applications/ClamAwake.app")" "$OLD_TARGET_HASH" "pmset 失败：旧 App 完全未动"
check_eq "$(cat "$R9/Library/PrivilegedHelperTools/com.clamawake.gate")" "OLD-DAEMON" "pmset 失败：旧 daemon 未动"
check_eq "$(cat "$R9/Library/Application Support/ClamAwakeGate/pin.plist")" "OLD-PIN" "pmset 失败：旧 pin 未动"
check_eq "$(pb "$R9/Library/Application Support/ClamAwakeGate/state.plist" gate_owned)" "true" "pmset 失败：旧 state 未动"
check_exists "$R9/state/app_running" "pmset 失败：旧 App 未被停止"
if order_has "$R9" "osascript" || order_has "$R9" "launchctl bootout"; then bad "pmset 失败不得停 App/bootout"; else ok "pmset 失败未触发停 App/bootout"; fi
check_eq "$(staging_leftovers "$R9")" "0" "失败退出后暂存目录已清理（I-3）"

# 目标保护：symlink / 非 ClamAwake / 普通文件 / 越界 target / staged 非法
R10="$(new_root "gs-replace-reject")"
mkdir -p "$R10/Applications"
ln -sfn "$APP_OLD" "$R10/Applications/ClamAwake.app"
gs_run "$R10" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 20 "目标为符号链接 → exit 20"
check_eq "$(readlink "$R10/Applications/ClamAwake.app")" "$APP_OLD" "符号链接目标未被覆盖"
R10B="$(new_root "gs-replace-notclam")"
mkdir -p "$R10B/Applications"
/bin/cp -R "$APP_NOTCLAM" "$R10B/Applications/ClamAwake.app"
gs_run "$R10B" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 20 "目标已存在且非 ClamAwake → exit 20（不覆盖未知 App）"
check_eq "$(pb "$R10B/Applications/ClamAwake.app/Contents/Info.plist" CFBundleIdentifier)" "com.example.other" "未知 App 未被覆盖"
if order_has "$R10B" "launchctl" || order_has "$R10B" "pmset"; then bad "目标拒绝时不应调用 launchctl/pmset"; else ok "目标拒绝时零副作用"; fi
R10C="$(new_root "gs-replace-file-target")"
mkdir -p "$R10C/Applications"
printf 'i am a file' > "$R10C/Applications/ClamAwake.app"
gs_run "$R10C" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 20 "目标为普通文件 → exit 20"
check_eq "$(cat "$R10C/Applications/ClamAwake.app")" "i am a file" "普通文件未被覆盖"
R10D="$(new_root "gs-replace-bad-target")"
mkdir -p "$R10D/Applications"
gs_run "$R10D" replace --staged-app "$APP_GOOD" --target /tmp/evil.app
check_rc 20 "test-root 下 --target 越界（/tmp/evil.app）→ exit 20"
check_not_exists /tmp/evil.app "未写入越界 target"
R10E="$(new_root "gs-replace-bad-staged")"
mkdir -p "$R10E/Applications"
/bin/cp -R "$APP_OLD" "$R10E/Applications/ClamAwake.app"
OLD_US_HASH=$(app_fullhash "$R10E/Applications/ClamAwake.app")
gs_run "$R10E" replace --staged-app "$APP_TAMPERED" --target /Applications/ClamAwake.app
check_rc 20 "staged App 被篡改 → exit 20"
check_eq "$(app_fullhash "$R10E/Applications/ClamAwake.app")" "$OLD_US_HASH" "staged 校验失败：旧 App 未动"
if order_has "$R10E" "pmset" || order_has "$R10E" "launchctl"; then bad "staged 校验失败：不应撤闸/动服务"; else ok "staged 校验失败：零副作用"; fi
check_eq "$(staging_leftovers "$R10E")" "0" "staged 校验失败后暂存目录已清理（I-3）"
gs_run "$R10E" replace --staged-app "$APP_GOOD" --target "$R10E/Other/ClamAwake.app"
check_rc 20 "test-root 下 --target 为非约定路径（非 /Applications/ClamAwake.app）→ exit 20"

# App 不响应 quit：TERM 兜底后成功；KILL 也无效 → exit 21 且不动旧 App/daemon
R11="$(new_root "gs-replace-term")"
mkdir -p "$R11/Applications" "$R11/Library/PrivilegedHelperTools" "$R11/Library/LaunchDaemons"
/bin/cp -R "$APP_OLD" "$R11/Applications/ClamAwake.app"
printf 'OLD-DAEMON' > "$R11/Library/PrivilegedHelperTools/com.clamawake.gate"
touch "$R11/state/job_loaded" "$R11/state/app_running" "$R11/state/app_ignore_quit"
printf '0\n' > "$R11/state/sleep_disabled"
gs_run "$R11" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "App 忽略 quit 时 TERM 兜底成功"
if order_has "$R11" "pkill -TERM -f"; then ok "记录 pkill -TERM -f 兜底"; else bad "应记录 pkill -TERM -f"; fi
check_not_exists "$R11/state/app_running" "TERM 后 App 停止"
check_eq "$(cdhash "$R11/Applications/ClamAwake.app")" "$APP_CDHASH" "TERM 兜底后 App 已替换"
R11B="$(new_root "gs-replace-unstoppable")"
mkdir -p "$R11B/Applications" "$R11B/Library/PrivilegedHelperTools" "$R11B/Library/LaunchDaemons"
/bin/cp -R "$APP_OLD" "$R11B/Applications/ClamAwake.app"
OLD_US2=$(app_fullhash "$R11B/Applications/ClamAwake.app")
printf 'OLD-DAEMON' > "$R11B/Library/PrivilegedHelperTools/com.clamawake.gate"
touch "$R11B/state/job_loaded" "$R11B/state/app_running" "$R11B/state/app_ignore_quit" "$R11B/state/app_unstoppable"
gs_run "$R11B" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 21 "App 无法停止（quit/TERM/KILL 均无效）→ exit 21"
check_eq "$(app_fullhash "$R11B/Applications/ClamAwake.app")" "$OLD_US2" "停 App 失败：旧 App 未动"
check_eq "$(cat "$R11B/Library/PrivilegedHelperTools/com.clamawake.gate")" "OLD-DAEMON" "停 App 失败：旧 daemon 未动"
if order_has "$R11B" "launchctl bootout"; then bad "停 App 失败不应 bootout"; else ok "停 App 失败未 bootout"; fi

# bootstrap 失败 → exit 22（新 App 已换好、旧 daemon 已 bootout；闸 0；可重跑）
R12="$(new_root "gs-replace-bootstrap-fail")"
mkdir -p "$R12/Applications" "$R12/Library/PrivilegedHelperTools"
/bin/cp -R "$APP_OLD" "$R12/Applications/ClamAwake.app"
touch "$R12/state/job_loaded" "$R12/state/bootstrap_fail"
printf '0\n' > "$R12/state/sleep_disabled"
gs_run "$R12" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 22 "bootstrap 失败 → exit 22"
check_contains "$CAP_ERR" "bootstrap" "bootstrap 失败有 stderr 诊断"
check_eq "$(pb "$R12/Applications/ClamAwake.app/Contents/Info.plist" CFBundleShortVersionString)" "0.4.0" "bootstrap 失败：新 App 已就位"
check_not_exists "$R12/state/job_loaded" "bootstrap 失败：旧 job 已 bootout、新 job 未加载"
check_eq "$(cat "$R12/state/sleep_disabled")" "0" "bootstrap 失败：闸保持 0（安全态）"
/bin/rm -f "$R12/state/bootstrap_fail"
gs_run "$R12" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "bootstrap 失败后重跑 replace 幂等成功"
check_exists "$R12/state/job_loaded" "重跑后 job 加载"

# 已在目标版本上重跑（幂等）
R13="$(new_root "gs-replace-rerun")"
mkdir -p "$R13/Applications"
/bin/cp -R "$APP_OLD" "$R13/Applications/ClamAwake.app"
touch "$R13/state/job_loaded"
printf '0\n' > "$R13/state/sleep_disabled"
gs_run "$R13" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "replace 首次 rc=0"
gs_run "$R13" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "在相同版本上重跑 replace rc=0（幂等）"
gs_run "$R13" verify --app "$R13/Applications/ClamAwake.app"
check_rc 0 "重跑后 verify 通过"
R14="$(new_root "gs-replace-unknown-target")"
mkdir -p "$R14/Applications"
/bin/cp -R "$APP_NOTCLAM" "$R14/Applications/ClamAwake.app"
touch "$R14/state/job_loaded"
gs_run "$R14" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 20 "目标已是未知 App → 拒绝覆盖（exit 20）"

# I-4 指定场景：旧 state 缺失 / owned=false + 假 pmset=1 + App 不在跑 → replace 后 pmset=0、desired=false
R15="$(new_root "gs-replace-residual-nostate")"
mkdir -p "$R15/Applications"
/bin/cp -R "$APP_OLD" "$R15/Applications/ClamAwake.app"
printf '1\n' > "$R15/state/sleep_disabled"
gs_run "$R15" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "旧 state 缺失 + pmset=1 + App 不在跑 → replace rc=0"
check_eq "$(cat "$R15/state/sleep_disabled")" "0" "I-4：旧 state 缺失 + 残留闸 → replace 后 pmset=0"
check_eq "$(pb "$R15/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "I-2：旧 0.3.11 无 state → desired=false"
check_contains "$CAP_OUT" "resume_desired=0" "I-2：旧 0.3.11 无 state → resume_desired=0"
gs_run "$R15" verify --app "$R15/Applications/ClamAwake.app"
check_rc 0 "残留闸清理后 verify 通过（pmset=0 已核对）"
R15B="$(new_root "gs-replace-residual-cleanstate")"
mkdir -p "$R15B/Applications" "$R15B/Library/Application Support/ClamAwakeGate"
/bin/cp -R "$APP_OLD" "$R15B/Applications/ClamAwake.app"
write_state_plist "$R15B/Library/Application Support/ClamAwakeGate/state.plist" false false
printf '1\n' > "$R15B/state/sleep_disabled"
gs_run "$R15B" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "旧 state owned=false/desired=false + pmset=1 → replace rc=0"
check_eq "$(cat "$R15B/state/sleep_disabled")" "0" "I-4：owned=false + 残留闸 → replace 后 pmset=0"
check_eq "$(pb "$R15B/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "旧 state desired=false → 新 desired=false"
check_contains "$CAP_OUT" "resume_desired=0" "输出 resume_desired=0"
# 旧 state 损坏 + pmset=1 → 撤闸 + desired=false + resume_desired=0
R15C="$(new_root "gs-replace-corrupt-state")"
mkdir -p "$R15C/Applications" "$R15C/Library/Application Support/ClamAwakeGate"
/bin/cp -R "$APP_OLD" "$R15C/Applications/ClamAwake.app"
write_state_plist "$R15C/Library/Application Support/ClamAwakeGate/state.plist" true true garbage
printf '1\n' > "$R15C/state/sleep_disabled"
gs_run "$R15C" replace --staged-app "$APP_GOOD" --target /Applications/ClamAwake.app
check_rc 0 "旧 state 损坏 + pmset=1 → replace rc=0"
check_eq "$(cat "$R15C/state/sleep_disabled")" "0" "旧 state 损坏 → 按 owned 撤闸"
check_eq "$(pb "$R15C/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "旧 state 损坏 → desired=false"
check_contains "$CAP_OUT" "resume_desired=0" "旧 state 损坏 → resume_desired=0"

section "7. install.sh 两拍与分支（PATH 桩；root 输出决定本地 resume 键）"
I_STATE=""; I_LOG=""; I_SYS=""; I_APP=""; I_STAGE=""; I_AFTER=""
init_install_case() {
  iname="$1"
  I_BASE="$TMP/icase-$iname"
  I_STATE="$I_BASE/state"
  I_LOG="$I_BASE/log"
  I_SYS="$I_STATE/sysroot"
  I_APP="$I_BASE/installed/ClamAwake.app"
  I_STAGE="$I_BASE/stage/ClamAwake.app"
  I_AFTER=""
  /bin/mkdir -p "$I_STATE" "$I_LOG" "$I_SYS" "$I_APP/Contents/MacOS" "$I_BASE/stage"
  cat > "$I_APP/Contents/MacOS/ClamAwake" <<'FAKE'
#!/bin/bash
case "$1" in
  status) if [ -f "$FAKE_STATUS_FILE" ]; then cat "$FAKE_STATUS_FILE"; else exit 3; fi ;;
  readme) echo "readme-stub-ok" ;;
esac
FAKE
  /bin/chmod 755 "$I_APP/Contents/MacOS/ClamAwake"
  /bin/cp -R "$APP_GOOD" "$I_STAGE"
}
install_run() {
  run_cap /usr/bin/env PATH="$ISTUB:/usr/bin:/bin:/usr/sbin:/sbin" \
    STUB_STATE="$I_STATE" STUB_LOG="$I_LOG" STUB_STAGE_APP="$I_STAGE" STUB_AFTER_STATUS="$I_AFTER" \
    FAKE_STATUS_FILE="$I_STATE/current.status" CLAWAKE_INSTALL_APP="$I_APP" CLAWAKE_SYSTEM_ROOT="$I_SYS" \
    /bin/sh "$INSTALL_SH" "$@"
}
write_status() {
  f="$1"; shift
  : > "$f"
  for line in "$@"; do printf '%s\n' "$line" >> "$f"; done
}
set_root_out() {
  printf 'gate_install=ok version=0.4.0 daemon=0000000000000000000000000000000000000000 protocol=1 install_mode=install.sh resume_desired=%s\n' "$1" > "$I_STATE/root_out"
}
install_fake_service_files() {
  /bin/mkdir -p "$I_SYS/Library/PrivilegedHelperTools" "$I_SYS/Library/LaunchDaemons" "$I_SYS/Library/Application Support/ClamAwakeGate" "$I_SYS/Library/Logs/ClamAwakeGate"
  printf 'daemon' > "$I_SYS/Library/PrivilegedHelperTools/com.clamawake.gate"
  printf 'plist' > "$I_SYS/Library/LaunchDaemons/com.clamawake.gate.plist"
  printf 'pin' > "$I_SYS/Library/Application Support/ClamAwakeGate/pin.plist"
  printf 'log' > "$I_SYS/Library/Logs/ClamAwakeGate/gate.log"
}
DMG_STUB="$TMP/local-stub.dmg"
printf 'dmg-stub\n' > "$DMG_STUB"
IOSA_LOG() { cat "$I_LOG/osascript.log" 2>/dev/null || true; }

# --- A：root 输出 resume_desired=1 → 写本地 resume 键、轮询恢复 battery 终态 ---
init_install_case "resume1"
write_status "$I_STATE/current.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=held" "gate_pending=" "gate_last_result=" "gate_desired=yes"
write_status "$I_STATE/new.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=held" "gate_pending=" "gate_last_result=applied" "gate_desired=yes"
I_AFTER="$I_STATE/new.status"
touch "$I_STATE/app_running"
set_root_out 1
install_run "$DMG_STUB"
check_rc 5 "A 首拍 exit 5（两拍预告）"
check_contains "$CAP_OUT" "needs_user_auth=yes" "A 首拍输出 needs_user_auth=yes"
check_contains "$CAP_OUT" "prompt_text=即将弹出管理员授权窗：请先告知用户「输入管理员密码以完成安装" "A 首拍 prompt_text 为安装管理员授权预告"
check_contains "$CAP_OUT" "安装/更新掌闸服务并锁定当前版本" "A 首拍 prompt_text 说明安装/更新掌闸服务并锁定当前版本"
check_contains "$CAP_OUT" "换装会停止当前保活" "A 首拍 prompt_text 说明换装会停止当前保活"
check_contains "$CAP_OUT" "旧 root state desired=true 且 gate_owned=true" "A 首拍 prompt_text 给出自动恢复条件（desired+owned）"
check_contains "$CAP_OUT" "才会自动恢复" "A 首拍 prompt_text 说明仅满足条件才自动恢复"
check_contains "$CAP_OUT" "旧 0.3.11 首次升级或其他情形不会自动恢复，装完后需手动开启：菜单，或 CLI 两拍 + 确认窗" "A 首拍 prompt_text 说明旧版首次升级等不自动恢复、需手动开启"
check_contains "$CAP_OUT" "安装/升级会同时清除残留的禁睡闸" "A 首拍 prompt_text 说明清除残留禁睡闸"
check_not_contains "$CAP_OUT" "完成后自动恢复" "A 首拍 prompt_text 不再承诺换装后自动恢复"
check_file_contains "$I_LOG/defaults.log" "defaults write com.clamawake.app authAnnouncedAt -int" "A 首拍写 authAnnouncedAt（int）"
check_file_contains "$I_LOG/defaults.log" "defaults write com.clamawake.app authAnnouncedAction -string install" "A 首拍写 authAnnouncedAction=install"
check_not_exists "$I_LOG/osascript.log" "A 首拍不弹授权（未调 osascript）"
check_not_exists "$I_LOG/hdiutil.log" "A 首拍不挂载 DMG"
check_not_exists "$I_LOG/open.log" "A 首拍不拉起 App"
install_run "$DMG_STUB"
check_rc 0 "A 第二拍 exit 0（resume_desired=1 轮询通过）"
check_contains "$CAP_OUT" "gate_install=ok version=0.4.0" "A 第二拍输出 root 事务回执"
check_contains "$CAP_OUT" "resume_desired=1" "A 输出含 root resume_desired=1"
check_contains "$CAP_OUT" "gate_desired=yes" "A 第二拍打印恢复后的 status（gate_desired=yes）"
check_contains "$CAP_OUT" "readme-stub-ok" "A 第二拍输出 readme"
check_contains "$CAP_OUT" "安装完成：已自动恢复保护" "A resume_desired=1 成功提示为已自动恢复保护"
check_not_contains "$CAP_OUT" "安装完成：未自动恢复保护" "A 不出现未自动恢复提示"
OSA=$(IOSA_LOG)
check_contains "$OSA" "osascript arg1=-e" "A 调 osascript -e"
check_contains "$OSA" "gate-service.sh' replace --staged-app" "A 调 DMG 内 gate-service.sh replace"
check_contains "$OSA" "--target /Applications/ClamAwake.app" "A 传 --target /Applications/ClamAwake.app"
check_not_contains "$OSA" "--resume-desired" "A root 命令不含 --resume-desired（I-2）"
check_not_contains "$OSA" "--was-gate-on" "A root 命令不含 --was-gate-on（I-2）"
check_contains "$OSA" "with administrator privileges" "A 使用管理员授权"
check_contains "$OSA" "ClamAwake 需要管理员权限来安装掌闸服务（一次授权，之后开关免密）" "A 授权窗 prompt 文案"
check_file_contains "$I_LOG/hdiutil.log" "hdiutil attach" "A 挂载 DMG"
check_file_contains "$I_LOG/hdiutil.log" "hdiutil detach" "A 卸载 DMG"
check_file_contains "$I_LOG/open.log" "open -b com.clamawake.app" "A open -b com.clamawake.app"
check_file_contains "$I_LOG/defaults.log" "defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true" "A root resume_desired=1 → 写本地 resume 键 true"
check_file_contains "$I_LOG/defaults.log" "defaults delete com.clamawake.app authAnnouncedAt" "A 第二拍消费 authAnnouncedAt"
check_file_contains "$I_LOG/defaults.log" "defaults delete com.clamawake.app authAnnouncedAction" "A 第二拍消费 authAnnouncedAction"
CUR_A=$(cat "$I_STATE/current.status")
check_contains "$CUR_A" "gate_lease=held" "A 轮询等到 gate_lease=held 终态"

# --- B：伪造 status（声称 battery/gate_lease=held）+ 旧本地 resume 键=1；root 输出 resume_desired=0 → 清本地键、不自动恢复 ---
init_install_case "forged-status"
write_status "$I_STATE/current.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=held" "gate_pending=" "gate_last_result=applied" "gate_desired=yes"
write_status "$I_STATE/new.status" "phase=stopped" "protecting=no" "sleep_guard=off" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
I_AFTER="$I_STATE/new.status"
touch "$I_STATE/app_running"
set_root_out 0
/bin/mkdir -p "$I_STATE/defaults"
printf '1' > "$I_STATE/defaults/com.clamawake.app.resumeKeepAliveOnLaunch"
install_run "$DMG_STUB"
check_rc 5 "B 首拍 exit 5"
install_run "$DMG_STUB"
check_rc 0 "B 第二拍 exit 0（root resume_desired=0：只拉起，不等恢复）"
OSA=$(IOSA_LOG)
check_contains "$OSA" "replace --staged-app" "B 调 replace"
check_not_contains "$OSA" "--resume-desired" "B root 命令不含 --resume-desired（伪造 status 不影响 root，I-2）"
check_not_contains "$OSA" "--was-gate-on" "B root 命令不含 --was-gate-on（I-2）"
check_contains "$CAP_OUT" "resume_desired=0" "B 输出 root resume_desired=0"
check_contains "$CAP_OUT" "phase=stopped" "B 打印启动后 status（未自动恢复保护）"
check_contains "$CAP_OUT" "安装完成：未自动恢复保护" "B resume_desired=0 成功提示说明未自动恢复保护"
check_contains "$CAP_OUT" "旧 0.3.11 首次升级、仅插电保活、残留闸或 App 未运行等情形不自动恢复" "B 成功提示列出不自动恢复情形"
check_contains "$CAP_OUT" "如需电池档保活请手动开启：菜单点击，或 CLI 两拍 + 确认窗" "B 成功提示说明手动开启方式"
check_contains "$CAP_OUT" "安装/升级已清除残留的禁睡闸" "B 成功提示说明已清除残留禁睡闸"
check_not_contains "$CAP_OUT" "安装完成：已自动恢复保护" "B 不出现已自动恢复提示"
if [ -f "$I_STATE/defaults/com.clamawake.app.resumeKeepAliveOnLaunch" ]; then bad "B resume_desired=0 时本地 resume 键应被清除（I-2）"; else ok "B resume_desired=0：本地 resume 键被清除（I-2）"; fi
check_file_contains "$I_LOG/open.log" "open -b com.clamawake.app" "B 仍拉起 App"
check_not_exists "$I_LOG/curl.log" "B 未走下载"

# --- C：root 输出 resume_desired=1 但保活未恢复 → exit 1 + 打印 status ---
init_install_case "resume-timeout"
write_status "$I_STATE/current.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
write_status "$I_STATE/new.status" "phase=stopped" "protecting=no" "sleep_guard=off" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=cancelled" "gate_desired=no"
I_AFTER="$I_STATE/new.status"
touch "$I_STATE/app_running"
set_root_out 1
install_run "$DMG_STUB"; check_rc 5 "C 首拍 exit 5"
install_run "$DMG_STUB"; check_rc 1 "C resume_desired=1 但 12s 内未恢复 → exit 1"
check_contains "$CAP_OUT" "gate_desired=no" "C 失败时打印 status"
check_contains "$CAP_ERR" "resume_desired=1" "C stderr 指明 root 指示 resume_desired=1"
check_contains "$CAP_ERR" "未在 12s 内恢复" "C stderr 说明恢复超时"
check_not_contains "$CAP_OUT" "安装完成：已自动恢复保护" "C 恢复失败时不打印已自动恢复成功提示"
check_not_contains "$CAP_OUT" "安装完成：未自动恢复保护" "C 失败不打印未自动恢复成功提示"

# --- D：取消 / 授权失败 / root 事务失败 ---
init_install_case "cancel"
write_status "$I_STATE/current.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
touch "$I_STATE/app_running"
install_run "$DMG_STUB"; check_rc 5 "D-cancel 首拍 exit 5"
printf 'cancel' > "$I_STATE/osascript.mode"
install_run "$DMG_STUB"; check_rc 4 "D-cancel 管理员授权取消 → exit 4"
check_contains "$CAP_OUT" "已取消：未安装掌闸服务，未改动现有安装" "D-cancel 输出取消文案"
check_not_exists "$I_LOG/open.log" "D-cancel 不拉起 App"
check_file_contains "$I_LOG/hdiutil.log" "hdiutil detach" "D-cancel 仍卸载 DMG（清理）"
if [ -f "$I_LOG/defaults.log" ] && grep -qF "resumeKeepAliveOnLaunch" "$I_LOG/defaults.log"; then bad "D-cancel 不应改 resume 键"; else ok "D-cancel 未改 resume 键"; fi
install_run "$DMG_STUB"; check_rc 5 "D-cancel 后重试须重新首拍（标记已消费）"

init_install_case "authfail"
touch "$I_STATE/app_running"
install_run "$DMG_STUB"; check_rc 5 "D-authfail 首拍 exit 5"
printf 'authfail' > "$I_STATE/osascript.mode"
install_run "$DMG_STUB"; check_rc 4 "D-authfail 管理员授权失败(-60005) → exit 4"
check_contains "$CAP_OUT" "已取消：未安装掌闸服务，未改动现有安装" "D-authfail 输出取消文案"

init_install_case "rootfail"
touch "$I_STATE/app_running"
install_run "$DMG_STUB"; check_rc 5 "D-rootfail 首拍 exit 5"
printf 'fail' > "$I_STATE/osascript.mode"
install_run "$DMG_STUB"; check_rc 1 "D-rootfail root 事务失败 → exit 1"
check_contains "$CAP_ERR" "安装未完成：系统睡眠已恢复默认；请重跑本脚本（幂等）" "D-rootfail stderr 提示重跑（幂等）"
check_contains "$CAP_ERR" "non-zero status" "D-rootfail 透传 osascript stderr"
check_not_contains "$CAP_OUT" "gate_install=ok" "D-rootfail stdout 无成功回执"
check_not_exists "$I_LOG/open.log" "D-rootfail 不拉起 App"
check_file_contains "$I_LOG/hdiutil.log" "hdiutil detach" "D-rootfail 仍卸载 DMG（清理）"

# root 成功但缺少 resume_desired 字段（旧版/异常输出）→ 失败退出，不自行猜测
init_install_case "no-resume-field"
touch "$I_STATE/app_running"
install_run "$DMG_STUB"; check_rc 5 "D-noresume 首拍 exit 5"
printf 'gate_install=ok version=0.4.0 daemon=0000000000000000000000000000000000000000 protocol=1 install_mode=install.sh\n' > "$I_STATE/root_out"
install_run "$DMG_STUB"; check_rc 1 "D-noresume root 回执缺 resume_desired → exit 1"
check_contains "$CAP_ERR" "resume_desired" "D-noresume stderr 指出缺 resume_desired"
check_not_exists "$I_LOG/open.log" "D-noresume 不猜测、不拉起 App"

# --- E：两拍标记边界：action 不符 / 过期 → 重新首拍 ---
init_install_case "markers"
write_status "$I_STATE/current.status" "phase=stopped" "protecting=no" "sleep_guard=off" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
touch "$I_STATE/app_running"
install_run "$DMG_STUB"; check_rc 5 "E 无标记首拍 exit 5"
/bin/mkdir -p "$I_STATE/defaults"
printf '%s' "$(/bin/date +%s)" > "$I_STATE/defaults/com.clamawake.app.authAnnouncedAt"
printf 'uninstall' > "$I_STATE/defaults/com.clamawake.app.authAnnouncedAction"
install_run "$DMG_STUB"; check_rc 5 "E action=uninstall 标记不满足 install → 仍首拍 exit 5"
check_eq "$(cat "$I_STATE/defaults/com.clamawake.app.authAnnouncedAction")" "install" "E 首拍将 action 改写为 install"
printf '%s' "$(( $(/bin/date +%s) - 301 ))" > "$I_STATE/defaults/com.clamawake.app.authAnnouncedAt"
printf 'install' > "$I_STATE/defaults/com.clamawake.app.authAnnouncedAction"
install_run "$DMG_STUB"; check_rc 5 "E 过期标记（>300s）→ 仍首拍 exit 5"
check_not_exists "$I_LOG/osascript.log" "E 三次首拍均未弹授权"
if [ "$(cat "$I_STATE/defaults/com.clamawake.app.authAnnouncedAt")" -gt "$(( $(/bin/date +%s) - 40 ))" ]; then ok "E 过期后重写新鲜 authAnnouncedAt"; else bad "E authAnnouncedAt 未刷新"; fi

# --- F：本地 DMG 缺失 / 用法错误 / 无参数下载 / 端口不就绪 ---
init_install_case "misc"
install_run "$TMP/no-such.dmg"; check_rc 1 "F 本地 DMG 不存在 → exit 1"
check_contains "$CAP_OUT" "本地 DMG 不存在" "F 提示本地 DMG 不存在"
if [ -f "$I_LOG/defaults.log" ] && grep -qF "authAnnouncedAt" "$I_LOG/defaults.log"; then bad "F DMG 缺失时不应写两拍标记"; else ok "F DMG 缺失时不写两拍标记"; fi
install_run --bogus; check_rc 2 "F 未知参数 → exit 2"
install_run --uninstall "$DMG_STUB"; check_rc 2 "F --uninstall 带 DMG 参数 → exit 2"
install_run --help; check_rc 0 "F --help → exit 0"
check_contains "$CAP_OUT" "sh install.sh [--uninstall] [本地DMG路径]" "F --help 打印用法"
check_contains "$CAP_OUT" "安装/升级行为：" "F --help 含安装/升级行为说明"
check_contains "$CAP_OUT" "管理员授权一次：安装/更新掌闸服务并锁定当前版本；换装会停止当前保活" "F usage 说明授权范围与换装停止保活"
check_contains "$CAP_OUT" "自动恢复保护仅限：旧 root state 有效且 desired=true 且 gate_owned=true" "F usage 给出自动恢复条件"
check_contains "$CAP_OUT" "旧 0.3.11 首次升级或其他情形（仅插电保活、残留闸、App 未运行等）不自动恢复；装完后需手动开启：菜单，或 CLI 两拍 + 确认窗" "F usage 说明不自动恢复情形与手动开启"
check_contains "$CAP_OUT" "安装/升级会清除残留的禁睡闸（SleepDisabled 置 0）" "F usage 说明清除残留禁睡闸"
check_not_contains "$CAP_OUT" "完成后自动恢复" "F usage 不承诺换装后自动恢复"

init_install_case "download"
write_status "$I_STATE/current.status" "phase=stopped" "protecting=no" "sleep_guard=off" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
write_status "$I_STATE/new.status" "phase=stopped" "protecting=no" "sleep_guard=off" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
I_AFTER="$I_STATE/new.status"
touch "$I_STATE/app_running"
install_run; check_rc 5 "F 无参数首拍 exit 5"
check_file_contains "$I_LOG/curl.log" "releases/latest/download/ClamAwake.dmg" "F 无参数走 curl 下载 latest DMG"
install_run; check_rc 0 "F 无参数第二拍 exit 0"
CURL_LINES=$(wc -l < "$I_LOG/curl.log" | tr -d ' ')
check_eq "$CURL_LINES" "2" "F 两拍各下载一次（curl 2 次）"
check_file_contains "$I_LOG/hdiutil.log" "hdiutil attach" "F 下载的 DMG 被挂载"

init_install_case "port-timeout"
touch "$I_STATE/app_running"
install_run "$DMG_STUB"; check_rc 5 "F-port 首拍 exit 5"
install_run "$DMG_STUB"; check_rc 1 "F 控制端口不就绪 → exit 1"
check_contains "$CAP_ERR" "控制端口未就绪" "F stderr 说明控制端口未就绪"

section "8. install.sh --uninstall（固定内联命令，不执行 App 脚本；M-4/I-3）"
init_install_case "uninst-none"
install_run --uninstall
check_rc 0 "U 未安装 → exit 0"
check_contains "$CAP_OUT" "gate_service=not_installed" "U 未安装输出 gate_service=not_installed"
if [ -f "$I_LOG/osascript.log" ] || [ -f "$I_LOG/curl.log" ] || [ -f "$I_LOG/hdiutil.log" ]; then bad "U 未安装不应弹授权/下载/挂载"; else ok "U 未安装不弹授权、不取包"; fi
if [ -f "$I_LOG/defaults.log" ] && grep -qF "authAnnounced" "$I_LOG/defaults.log"; then bad "U 未安装不应写两拍标记"; else ok "U 未安装不写两拍标记"; fi

# 仅残留 ClamAwakeGate 目录 / 日志目录 → 按已安装处理（两拍 → 清理），不报 not_installed（M-4）
init_install_case "uninst-residue-support"
/bin/mkdir -p "$I_SYS/Library/Application Support/ClamAwakeGate"
printf 'pin' > "$I_SYS/Library/Application Support/ClamAwakeGate/pin.plist"
install_run --uninstall; check_rc 5 "U 仅残留 support 目录 → 仍两拍 exit 5（不误报 not_installed，M-4）"
printf '%s' "$I_SYS" > "$I_STATE/uninstall_sim"
install_run --uninstall; check_rc 0 "U 仅残留 support 目录第二拍 → 清理 exit 0"
check_not_exists "$I_SYS/Library/Application Support/ClamAwakeGate" "U support 残留目录已清理"
init_install_case "uninst-residue-log"
/bin/mkdir -p "$I_SYS/Library/Logs/ClamAwakeGate"
printf 'log' > "$I_SYS/Library/Logs/ClamAwakeGate/gate.log"
install_run --uninstall; check_rc 5 "U 仅残留日志目录 → 仍两拍 exit 5（不误报 not_installed，M-4）"
printf '%s' "$I_SYS" > "$I_STATE/uninstall_sim"
install_run --uninstall; check_rc 0 "U 仅残留日志目录第二拍 → 清理 exit 0"
check_not_exists "$I_SYS/Library/Logs/ClamAwakeGate" "U 日志残留目录已清理"

# 已安装完整服务（新 App 带 gate-service.sh 也一样）→ 固定内联命令，不执行 App 脚本
init_install_case "uninst-full"
install_fake_service_files
/bin/mkdir -p "$I_APP/Contents/Resources/Gate"
printf '#!/bin/bash\necho SHOULD_NOT_RUN >&2\nexit 0\n' > "$I_APP/Contents/Resources/Gate/gate-service.sh"
/bin/chmod 755 "$I_APP/Contents/Resources/Gate/gate-service.sh"
printf '%s' "$I_SYS" > "$I_STATE/uninstall_sim"
install_run --uninstall; check_rc 5 "U 已安装首拍 exit 5"
check_contains "$CAP_OUT" "needs_user_auth=yes" "U 首拍输出 needs_user_auth=yes"
check_contains "$CAP_OUT" "prompt_text=即将弹出管理员授权窗：请先告知用户「输入管理员密码以卸载掌闸服务并恢复系统默认睡眠" "U 首拍 prompt_text 为卸载授权预告"
check_file_contains "$I_LOG/defaults.log" "authAnnouncedAction -string uninstall" "U 首拍写 authAnnouncedAction=uninstall"
if [ -f "$I_LOG/osascript.log" ] || [ -f "$I_LOG/hdiutil.log" ] || [ -f "$I_LOG/curl.log" ]; then bad "U 首拍不应弹授权/挂载/下载"; else ok "U 首拍不弹授权、不取包"; fi
install_run --uninstall; check_rc 0 "U 已安装第二拍 exit 0"
check_contains "$CAP_OUT" "gate_service=not_installed" "U 完成输出 gate_service=not_installed"
check_contains "$CAP_OUT" "已卸载：电池档开关将回退为管理员密码授权；ClamAwake 已停止" "U 完成输出卸载文案"
OSA=$(IOSA_LOG)
check_contains "$OSA" "/usr/bin/pmset -a disablesleep 0" "U 内联命令：pmset 0"
check_contains "$OSA" "/bin/launchctl asuser" "U 内联命令：launchctl asuser 停 App"
check_contains "$OSA" 'pgrep -f \"$APP_PAT\"' "U 内联命令：按可执行路径锚定匹配 App（M-4）"
check_contains "$OSA" "/usr/bin/pkill -TERM -f" "U 内联命令：TERM 兜底（按路径锚定）"
check_contains "$OSA" "/usr/bin/pkill -KILL -f" "U 内联命令：KILL 兜底（按路径锚定）"
check_contains "$OSA" "/bin/launchctl bootout system/com.clamawake.gate" "U 内联命令：bootout daemon"
check_contains "$OSA" "/bin/rm -f /Library/LaunchDaemons/com.clamawake.gate.plist /Library/PrivilegedHelperTools/com.clamawake.gate" "U 内联命令：删除 plist/daemon"
check_contains "$OSA" '/bin/rm -rf \"/Library/Application Support/ClamAwakeGate\" /Library/Logs/ClamAwakeGate' "U 内联命令：删除 pin/state/log"
check_contains "$OSA" "uninstall-failed: leftover" "U 内联命令：核对关键路径已删除（M-4）"
check_contains "$OSA" "uninstall-failed: job still loaded" "U 内联命令：核对 launchd job 已卸载（M-4）"
check_contains "$OSA" "uninstall-failed: SleepDisabled=" "U 内联命令：核对 pmset 为 0（M-4）"
check_contains "$OSA" "uninstall-failed: app still running" "U 内联命令：核对 App 已停止（M-4）"
check_not_contains "$OSA" "gate-service.sh" "U 不执行用户可写 App 的 gate-service.sh（I-3）"
check_not_contains "$OSA" "$I_APP" "U 根命令不含用户可写 App 路径（I-3）"
check_contains "$OSA" "with administrator privileges" "U 使用管理员授权"
check_file_contains "$I_LOG/defaults.log" "defaults delete com.clamawake.app authAnnouncedAt" "U 第二拍消费标记"
if [ -f "$I_LOG/curl.log" ] || [ -f "$I_LOG/hdiutil.log" ]; then bad "U 不应下载/挂载 DMG"; else ok "U 不取包/不挂载"; fi
check_not_exists "$I_SYS/Library/PrivilegedHelperTools/com.clamawake.gate" "U 清理后 daemon 不存在"
check_not_exists "$I_SYS/Library/LaunchDaemons/com.clamawake.gate.plist" "U 清理后 plist 不存在"
check_not_exists "$I_SYS/Library/Application Support/ClamAwakeGate" "U 清理后 support 目录不存在"
check_not_exists "$I_SYS/Library/Logs/ClamAwakeGate" "U 清理后 log 目录不存在"

# root 回执成功但关键路径仍残留 → install.sh 本侧核对失败 exit 1（M-4）
init_install_case "uninst-leftover"
install_fake_service_files
printf '%s' "$I_SYS" > "$I_STATE/uninstall_sim"
touch "$I_STATE/uninstall_leftover"
install_run --uninstall; check_rc 5 "U-leftover 首拍 exit 5"
install_run --uninstall; check_rc 1 "U-leftover root 返回成功但关键路径仍残留 → exit 1"
check_contains "$CAP_ERR" "卸载后仍残留" "U-leftover stderr 指出残留路径"
check_contains "$CAP_ERR" "卸载未完成" "U-leftover stderr 说明卸载未完成"
check_not_contains "$CAP_OUT" "已卸载：" "U-leftover 不打印已卸载文案"

# 取消 → exit 4；失败 → exit 1
init_install_case "uninst-cancel"
install_fake_service_files
printf '%s' "$I_SYS" > "$I_STATE/uninstall_sim"
install_run --uninstall; check_rc 5 "U-cancel 首拍 exit 5"
printf 'cancel' > "$I_STATE/osascript.mode"
install_run --uninstall; check_rc 4 "U-cancel 授权取消 → exit 4"
check_contains "$CAP_OUT" "已取消：未卸载掌闸服务，未改动现有安装" "U-cancel 输出取消文案"
check_exists "$I_SYS/Library/PrivilegedHelperTools/com.clamawake.gate" "U-cancel 服务文件未动"

init_install_case "uninst-fail"
install_fake_service_files
printf '%s' "$I_SYS" > "$I_STATE/uninstall_sim"
install_run --uninstall; check_rc 5 "U-fail 首拍 exit 5"
printf 'fail' > "$I_STATE/osascript.mode"
install_run --uninstall; check_rc 1 "U-fail root 卸载失败 → exit 1"
check_contains "$CAP_ERR" "卸载未完成" "U-fail stderr 提示"
check_exists "$I_SYS/Library/PrivilegedHelperTools/com.clamawake.gate" "U-fail 服务文件仍在"

section "9. install.sh + gate-service.sh 端到端（osascript 桩执行真实 replace，--test-root）"
E2E_BASE="$TMP/e2e"
E2E_STAGE_DIR="$E2E_BASE/stage"
mkdir -p "$E2E_STAGE_DIR"
make_e2e_staged_app() {
  # make_e2e_staged_app <dest.app> <test-root>：把 gate-service.sh 包装成「真脚本 --test-root <root>」
  mes_dest="$1"; mes_root="$2"
  /bin/cp -R "$APP_GOOD" "$mes_dest"
  cat > "$mes_dest/Contents/Resources/Gate/gate-service.sh" <<WRAP
#!/bin/bash
exec /bin/bash '$GATE_SERVICE' --test-root '$mes_root' "\$@"
WRAP
  /bin/chmod 755 "$mes_dest/Contents/Resources/Gate/gate-service.sh"
  /usr/bin/codesign --force --sign - --options runtime "$mes_dest" >/dev/null 2>&1 || return 1
  return 0
}

# --- E2E-1：旧 root state 活跃持有（desired=true+owned=true）→ 真 replace 输出 resume_desired=1 → 本地键+恢复轮询 ---
E2E_ROOT="$(new_root "e2e/root")"
mkdir -p "$E2E_ROOT/Applications"
/bin/cp -R "$APP_OLD" "$E2E_ROOT/Applications/ClamAwake.app"
mkdir -p "$E2E_ROOT/Library/PrivilegedHelperTools" "$E2E_ROOT/Library/LaunchDaemons" "$E2E_ROOT/Library/Application Support/ClamAwakeGate"
printf 'OLD-DAEMON' > "$E2E_ROOT/Library/PrivilegedHelperTools/com.clamawake.gate"
printf 'OLD-PLIST' > "$E2E_ROOT/Library/LaunchDaemons/com.clamawake.gate.plist"
printf 'OLD-PIN' > "$E2E_ROOT/Library/Application Support/ClamAwakeGate/pin.plist"
write_state_plist "$E2E_ROOT/Library/Application Support/ClamAwakeGate/state.plist" true true
touch "$E2E_ROOT/state/job_loaded" "$E2E_ROOT/state/app_running"
printf '1\n' > "$E2E_ROOT/state/sleep_disabled"
E2E_STAGED="$E2E_STAGE_DIR/Resume.app"
make_e2e_staged_app "$E2E_STAGED" "$E2E_ROOT" || die "构建 E2E-1 staged App 失败"
/usr/bin/codesign --verify --deep --strict --all-architectures "$E2E_STAGED" >/dev/null 2>&1; check_eq "$?" "0" "E2E-1：带包装的 staged App 签名通过"
E2E_STAGED_CDHASH=$(cdhash "$E2E_STAGED")
check_match "$E2E_STAGED_CDHASH" '^[0-9a-f]{40}$' "E2E-1：staged App CDHash 可解析"

init_install_case "e2e-resume1"
I_STAGE="$E2E_STAGED"
write_status "$I_STATE/current.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
write_status "$I_STATE/new.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=held" "gate_pending=" "gate_last_result=applied" "gate_desired=yes"
I_AFTER="$I_STATE/new.status"
touch "$I_STATE/app_running"
printf 'e2e' > "$I_STATE/osascript.mode"
install_run "$DMG_STUB"; check_rc 5 "E2E-1 首拍 exit 5"
install_run "$DMG_STUB"; check_rc 0 "E2E-1 第二拍 exit 0（真 gate-service replace 成功）"
check_contains "$CAP_OUT" "gate_install=ok version=0.4.0" "E2E-1 stdout 含真 replace 回执"
check_contains "$CAP_OUT" "resume_desired=1" "E2E-1 输出 root resume_desired=1"
check_contains "$CAP_OUT" "gate_desired=yes" "E2E-1 恢复后 status 含 gate_desired=yes"
check_contains "$CAP_OUT" "readme-stub-ok" "E2E-1 输出 readme"
check_contains "$CAP_OUT" "安装完成：已自动恢复保护" "E2E-1 成功提示为已自动恢复保护"
E2E_CMD=$(cat "$I_STATE/e2e_cmd.sh" 2>/dev/null || true)
check_contains "$E2E_CMD" "replace --staged-app" "E2E-1 实际执行命令为 replace"
check_contains "$E2E_CMD" "--target /Applications/ClamAwake.app" "E2E-1 实际执行含 --target"
check_not_contains "$E2E_CMD" "--resume-desired" "E2E-1 实际命令不含 --resume-desired（I-2）"
check_not_contains "$E2E_CMD" "--was-gate-on" "E2E-1 实际命令不含 --was-gate-on（I-2）"
check_eq "$(pb "$E2E_ROOT/Applications/ClamAwake.app/Contents/Info.plist" CFBundleShortVersionString)" "0.4.0" "E2E-1 目标 App 升至 0.4.0"
check_eq "$(cdhash "$E2E_ROOT/Applications/ClamAwake.app")" "$E2E_STAGED_CDHASH" "E2E-1 目标 App CDHash == staged"
check_eq "$(pb "$E2E_ROOT/Library/Application Support/ClamAwakeGate/state.plist" desired)" "true" "E2E-1 state.desired=true（旧 state 活跃持有 → root 自判）"
check_eq "$(pb "$E2E_ROOT/Library/Application Support/ClamAwakeGate/state.plist" gate_owned)" "false" "E2E-1 state.gate_owned=false"
check_eq "$(pb "$E2E_ROOT/Library/Application Support/ClamAwakeGate/pin.plist" client_cdhash)" "$E2E_STAGED_CDHASH" "E2E-1 pin 钉住安装后目标 App CDHash"
check_eq "$(pb "$E2E_ROOT/Library/Application Support/ClamAwakeGate/pin.plist" install_mode)" "install.sh" "E2E-1 pin.install_mode=install.sh"
check_eq "$(cat "$E2E_ROOT/state/sleep_disabled")" "0" "E2E-1 pmset 被 root 事务置 0"
check_not_exists "$E2E_ROOT/state/app_running" "E2E-1 旧 App 已被停"
E2E_PMSET=$(order_idx "$E2E_ROOT" "pmset -a disablesleep 0")
E2E_QUIT=$(order_idx "$E2E_ROOT" 'osascript -e quit app "ClamAwake"')
E2E_BOOTOUT=$(order_idx "$E2E_ROOT" "launchctl bootout system/com.clamawake.gate")
E2E_BOOTSTRAP=$(order_idx "$E2E_ROOT" "launchctl bootstrap system")
if [ "$E2E_PMSET" -gt 0 ] && [ "$E2E_QUIT" -gt "$E2E_PMSET" ] && [ "$E2E_BOOTOUT" -gt "$E2E_QUIT" ] && [ "$E2E_BOOTSTRAP" -gt "$E2E_BOOTOUT" ]; then
  ok "E2E-1 顺序：pmset 0 → quit → bootout → bootstrap"
else
  bad "E2E-1 顺序不符：pmset=$E2E_PMSET quit=$E2E_QUIT bootout=$E2E_BOOTOUT bootstrap=$E2E_BOOTSTRAP"
fi
gs_run "$E2E_ROOT" verify --app "$E2E_ROOT/Applications/ClamAwake.app"
check_rc 0 "E2E-1 后 verify 通过"
check_eq "$(order_count "$E2E_ROOT" "pmset -a disablesleep 1")" "0" "E2E-1 全程无 pmset 1 写（闸恢复由 App hold 负责，不碰真实系统）"
check_eq "$(staging_leftovers "$E2E_ROOT")" "0" "E2E-1 root 暂存目录已清理（I-3）"
check_eq "$(/usr/bin/find "$E2E_ROOT/Applications" -maxdepth 1 -mindepth 1 | wc -l | tr -d ' ')" "1" "E2E-1 /Applications 下只有 ClamAwake.app（I-3）"
check_file_contains "$I_LOG/defaults.log" "resumeKeepAliveOnLaunch -bool true" "E2E-1 root resume_desired=1 → 写本地 resume 键"

# --- E2E-2：I-2 核心。旧 0.3.11 无 state + App 未跑/伪造 status 称 battery 闸在 + 本地 resume 键被预置 1 ---
# 真 replace 自读：无 state → resume_desired=0；pmset=1 → 撤闸到 0；install.sh 清本地 resume 键、不自动恢复保护。
E2E_ROOT2="$(new_root "e2e/root2")"
mkdir -p "$E2E_ROOT2/Applications"
/bin/cp -R "$APP_OLD" "$E2E_ROOT2/Applications/ClamAwake.app"
touch "$E2E_ROOT2/state/app_running"
printf '1\n' > "$E2E_ROOT2/state/sleep_disabled"
E2E_STAGED2="$E2E_STAGE_DIR/FirstUpgrade.app"
make_e2e_staged_app "$E2E_STAGED2" "$E2E_ROOT2" || die "构建 E2E-2 staged App 失败"
E2E_STAGED2_CDHASH=$(cdhash "$E2E_STAGED2")

init_install_case "e2e-first-upgrade"
I_STAGE="$E2E_STAGED2"
# 伪造 status：同用户可占控制端口返回 battery/gate_lease=held 等
write_status "$I_STATE/current.status" "phase=running" "protecting=yes" "sleep_guard=on" "mode=battery" "gate_service=ready" "gate_lease=held" "gate_pending=" "gate_last_result=applied" "gate_desired=yes"
write_status "$I_STATE/new.status" "phase=stopped" "protecting=no" "sleep_guard=off" "mode=battery" "gate_service=ready" "gate_lease=none" "gate_pending=" "gate_last_result=" "gate_desired=no"
I_AFTER="$I_STATE/new.status"
touch "$I_STATE/app_running"
/bin/mkdir -p "$I_STATE/defaults"
printf '1' > "$I_STATE/defaults/com.clamawake.app.resumeKeepAliveOnLaunch"
printf 'battery' > "$I_STATE/defaults/com.clamawake.app.keepAliveMode"
printf 'e2e' > "$I_STATE/osascript.mode"
install_run "$DMG_STUB"; check_rc 5 "E2E-2 首拍 exit 5"
install_run "$DMG_STUB"; check_rc 0 "E2E-2 第二拍 exit 0（首次升级不自动恢复）"
check_contains "$CAP_OUT" "gate_install=ok version=0.4.0" "E2E-2 stdout 含真 replace 回执"
check_contains "$CAP_OUT" "resume_desired=0" "E2E-2 输出 root resume_desired=0（旧 0.3.11 无 state，I-2）"
check_not_contains "$CAP_OUT" "resume_desired=1" "E2E-2 不出现 resume_desired=1"
check_contains "$CAP_OUT" "phase=stopped" "E2E-2 拉起后 status 为未保护（不自动恢复）"
check_contains "$CAP_OUT" "安装完成：未自动恢复保护" "E2E-2 成功提示说明未自动恢复保护"
check_not_contains "$CAP_OUT" "安装完成：已自动恢复保护" "E2E-2 不出现已自动恢复提示"
E2E2_CMD=$(cat "$I_STATE/e2e_cmd.sh" 2>/dev/null || true)
check_not_contains "$E2E2_CMD" "--resume-desired" "E2E-2 实际 root 命令不含 --resume-desired（I-2）"
check_not_contains "$E2E2_CMD" "--was-gate-on" "E2E-2 实际 root 命令不含 --was-gate-on（I-2）"
check_eq "$(pb "$E2E_ROOT2/Applications/ClamAwake.app/Contents/Info.plist" CFBundleShortVersionString)" "0.4.0" "E2E-2 目标 App 升至 0.4.0"
check_eq "$(cdhash "$E2E_ROOT2/Applications/ClamAwake.app")" "$E2E_STAGED2_CDHASH" "E2E-2 目标 App CDHash == staged"
check_eq "$(pb "$E2E_ROOT2/Library/Application Support/ClamAwakeGate/state.plist" desired)" "false" "E2E-2 state.desired=false（旧 0.3.11 无 state 不接续授权，I-2）"
check_eq "$(cat "$E2E_ROOT2/state/sleep_disabled")" "0" "E2E-2 pmset=1 残留闸被 root 事务撤到 0（I-4）"
check_not_exists "$E2E_ROOT2/state/app_running" "E2E-2 旧 App 已被停"
check_eq "$(pb "$E2E_ROOT2/Library/Application Support/ClamAwakeGate/pin.plist" client_cdhash)" "$E2E_STAGED2_CDHASH" "E2E-2 pin 钉住新目标 App CDHash"
if [ -f "$I_STATE/defaults/com.clamawake.app.resumeKeepAliveOnLaunch" ]; then bad "E2E-2 resume_desired=0：伪造/遗留本地 resume 键应被清除（I-2）"; else ok "E2E-2 resume_desired=0：本地 resume 键被清除（I-2）"; fi
check_file_contains "$I_LOG/defaults.log" "defaults delete com.clamawake.app resumeKeepAliveOnLaunch" "E2E-2 显式删除本地 resume 键"
check_file_contains "$I_LOG/open.log" "open -b com.clamawake.app" "E2E-2 仍拉起 App"
gs_run "$E2E_ROOT2" verify --app "$E2E_ROOT2/Applications/ClamAwake.app"
check_rc 0 "E2E-2 后 verify 通过"
check_eq "$(staging_leftovers "$E2E_ROOT2")" "0" "E2E-2 root 暂存目录已清理（I-3）"
check_eq "$(order_count "$E2E_ROOT2" "pmset -a disablesleep 1")" "0" "E2E-2 全程无 pmset 1 写"

section "10. 收尾核对：真实系统零改动"
REAL_PMSET_AFTER=$(/usr/bin/pmset -g 2>/dev/null | grep -i sleepdisabled || true)
check_eq "$REAL_PMSET_AFTER" "$REAL_PMSET_BEFORE" "真实 pmset SleepDisabled 测试前后不变（${REAL_PMSET_BEFORE}）"
REAL_PIDS_AFTER=$(/usr/bin/pgrep -f '/Applications/ClamAwake.app/Contents/MacOS/ClamAwake' 2>/dev/null | /usr/bin/sort | tr '\n' ' ' || true)
check_eq "$REAL_PIDS_AFTER" "$REAL_PIDS_BEFORE" "生产 ClamAwake pid 不变（${REAL_PIDS_BEFORE}）"
REAL_JOB_AFTER=$(/bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1 && echo loaded || echo absent)
check_eq "$REAL_JOB_AFTER" "$REAL_JOB_BEFORE" "系统域 com.clamawake.gate 状态不变（${REAL_JOB_BEFORE}）"
REAL_LIB_AFTER=$(lib_clamsnap)
check_eq "$REAL_LIB_AFTER" "$REAL_LIB_BEFORE" "/Library 无新增 ClamAwake 文件"
if [ "$REAL_APP_EXISTS_BEFORE" = "1" ] && [ -d /Applications/ClamAwake.app ]; then
  check_eq "$(app_fullhash /Applications/ClamAwake.app)" "$REAL_APPHASH_BEFORE" "/Applications/ClamAwake.app 全量 hash 不变"
  check_eq "$(/usr/bin/stat -f '%m' /Applications/ClamAwake.app 2>/dev/null || true)" "$REAL_APPMTIME_BEFORE" "/Applications/ClamAwake.app mtime 不变"
else
  if [ "$REAL_APP_EXISTS_BEFORE" = "0" ] && [ ! -d /Applications/ClamAwake.app ]; then ok "/Applications/ClamAwake.app 仍不存在"; else bad "/Applications/ClamAwake.app 存在状态改变"; fi
fi
check_not_exists /tmp/evil.app "未写入越界 target /tmp/evil.app"

printf '\n==================== 汇总 ====================\n'
printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
if [ "$FAIL" -ne 0 ]; then
  exit 1
fi
exit 0
