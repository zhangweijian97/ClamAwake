#!/bin/bash
# ClamAwake 掌闸服务 root 事务脚本（0.4.0）
#
# 位置：App 内 Contents/Resources/Gate/gate-service.sh；由 install.sh / App 菜单经一次管理员授权
#       （osascript「do shell script … with administrator privileges」）以 root 调用。
# 设计依据：设计/2026-12-29-开关免密-B-root掌闸服务实施单.md §6.3（另见 §2.2、§3.2、§6.6、§9.5）。
#
# 子命令：
#   install   --in-app --app <App路径>
#   replace   --staged-app <App路径> --target /Applications/ClamAwake.app
#   uninstall [--stop-app]
#   verify    --app <App路径>
#   兼容旧参数（评审 I-2：不再作为 root 决策依据，仅校验取值后忽略）：--was-gate-on / --desired / --resume-desired
#
# 信任模型（评审 I-2/I-3/I-4/M-4）：
#   - 用户态 status 文本与命令行 0/1 标志一律不作为授权依据。root 自己读取旧 root state
#     （/Library/Application Support/ClamAwakeGate/state.plist）与实际 pmset：
#       * 撤闸（need_clear）：实际 pmset SleepDisabled=1，或旧 state.gate_owned=true（含 state 损坏→owned）。
#       * 自动恢复授权 resume_desired=1：仅当旧 state 有效且 desired=true 且 gate_owned=true
#         （存在经授权的活跃闸持有）。旧 0.3.11 无 state、残留闸、仅 plugged、App 未运行/仅断开残留 desired → 0。
#   - 校验-拷贝 TOCTOU：先把 App（install/replace）完整复制到 root 属主随机暂存目录（mktemp -d，700；
#     生产 /private/var/tmp，测试 <test-root>/tmp），对 root 属主副本做签名/runtime/identifier/版本/CDHash 校验，
#     daemon 落盘前再对"实际将落盘"的 root 属主副本复验；replace 的备份/换位全部在该暂存目录内完成，
#     不再在 /Applications 下使用可预测的 .new.$$ / .old.$$ 名。
#   - 成功输出：gate_install=ok version=… daemon=… protocol=… install_mode=… resume_desired=0|1
#     （install.sh 只据此决定是否写本地 resumeKeepAliveOnLaunch=true）。
#
# 退出码：0 成功；2 用法/参数错误（含 root 下传 --test-root）；
#         20 载荷校验失败；21 撤闸/停旧 App 失败；22 daemon/App 文件、plist 或启动失败；
#         23 安装后校验失败。非零均写 stderr 诊断。
#
# 测试接缝：--test-root <dir>（仅非 root 可用；root 下拒绝）把系统路径映射到 <dir>/Library/...，
#           暂存目录映射到 <dir>/tmp，launchctl/pmset/osascript/pgrep/pkill 走 <dir>/bin/ 的桩，跳过 chown；
#           生产调用永不传该参数。
#
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

APP_VERSION="0.4.1"
BUNDLE_VERSION="12"
PROTOCOL_VERSION=1
APP_IDENTIFIER="com.clamawake.app"
DAEMON_IDENTIFIER="com.clamawake.gate"
DAEMON_LABEL="com.clamawake.gate"
DEFAULT_TARGET="/Applications/ClamAwake.app"

# 绝对路径工具（生产固定；测试桩仅覆盖 launchctl/pmset/osascript/pgrep/pkill）
CODESIGN=/usr/bin/codesign
PLUTIL=/usr/bin/plutil
PLIST_BUDDY=/usr/libexec/PlistBuddy
DITTO=/usr/bin/ditto
STAT=/usr/bin/stat
ID=/usr/bin/id
RM=/bin/rm
MV=/bin/mv
CP=/bin/cp
CAT=/bin/cat
MKDIR=/bin/mkdir
CHMOD=/bin/chmod
CHOWN=/usr/sbin/chown
SLEEP=/bin/sleep
DATE=/bin/date
UUIDGEN=/usr/bin/uuidgen
PRINTF=/usr/bin/printf
AWK=/usr/bin/awk
SED=/usr/bin/sed
GREP=/usr/bin/grep
HEAD=/usr/bin/head
DIRNAME=/usr/bin/dirname
BASENAME=/usr/bin/basename
MKTEMP=/usr/bin/mktemp
FIND=/usr/bin/find

LAUNCHCTL_TOOL=/bin/launchctl
PMSET_TOOL=/usr/bin/pmset
OSASCRIPT_TOOL=/usr/bin/osascript
PGREP_TOOL=/usr/bin/pgrep
PKILL_TOOL=/usr/bin/pkill

usage() {
  "$CAT" <<'USAGE'
用法：
  gate-service.sh install   --in-app --app <App路径>
  gate-service.sh replace   --staged-app <App路径> --target /Applications/ClamAwake.app
  gate-service.sh uninstall [--stop-app]
  gate-service.sh verify    --app <App路径>
  兼容旧参数（校验取值后忽略；root 自行依据旧 root state + 实际 pmset 决策）：
    --was-gate-on 0|1 / --desired 0|1 / --resume-desired 0|1
  （测试接缝）gate-service.sh --test-root <dir> <子命令> …   # 仅非 root 可用
USAGE
}

die() {
  local code="$1"; shift
  "$PRINTF" 'gate-service: error: %s\n' "$*" >&2
  exit "$code"
}

reject_newline() {
  local value="$1" name="$2"
  case "$value" in
    *$'\n'*|*$'\r'*) die 2 "$name 含换行符，拒绝" ;;
  esac
}

require_absolute() {
  local value="$1" name="$2"
  case "$value" in
    /*) ;;
    *) die 2 "$name 必须是绝对路径: $value" ;;
  esac
}

# ---------- 参数解析 ----------
SUBCOMMAND=""
TEST_ROOT=""
TEST_MODE=0
APP_ARG=""
STAGED_ARG=""
TARGET_ARG=""
STOP_APP=0

while [ $# -gt 0 ]; do
  case "$1" in
    --test-root)
      [ $# -ge 2 ] || { usage >&2; die 2 "--test-root 缺少目录参数"; }
      TEST_ROOT="$2"; shift 2 ;;
    install|replace|uninstall|verify)
      [ -z "$SUBCOMMAND" ] || die 2 "只能指定一个子命令"
      SUBCOMMAND="$1"; shift ;;
    --in-app) shift ;;
    --app)
      [ $# -ge 2 ] || die 2 "--app 缺少路径"
      APP_ARG="$2"; shift 2 ;;
    --staged-app)
      [ $# -ge 2 ] || die 2 "--staged-app 缺少路径"
      STAGED_ARG="$2"; shift 2 ;;
    --target)
      [ $# -ge 2 ] || die 2 "--target 缺少路径"
      TARGET_ARG="$2"; shift 2 ;;
    --was-gate-on)
      [ $# -ge 2 ] || die 2 "--was-gate-on 缺少数值"
      case "$2" in 0|1) ;; *) die 2 "--was-gate-on 只接受 0 或 1: $2" ;; esac
      shift 2 ;;
    --desired)
      [ $# -ge 2 ] || die 2 "--desired 缺少数值"
      case "$2" in 0|1) ;; *) die 2 "--desired 只接受 0 或 1: $2" ;; esac
      shift 2 ;;
    --resume-desired)
      [ $# -ge 2 ] || die 2 "--resume-desired 缺少数值"
      case "$2" in 0|1) ;; *) die 2 "--resume-desired 只接受 0 或 1: $2" ;; esac
      shift 2 ;;
    --stop-app) STOP_APP=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die 2 "未知参数: $1" ;;
  esac
done

CURRENT_UID="$("$ID" -u)"
if [ -n "$TEST_ROOT" ]; then
  [ "$CURRENT_UID" != "0" ] || die 2 "--test-root 仅允许非 root 运行（root 下拒绝）"
  TEST_MODE=1
fi

if [ "$TEST_MODE" = "1" ]; then
  reject_newline "$TEST_ROOT" "--test-root"
  case "$TEST_ROOT" in /*) ;; *) TEST_ROOT="$PWD/$TEST_ROOT" ;; esac
  [ -d "$TEST_ROOT" ] || die 2 "--test-root 目录不存在: $TEST_ROOT"
  TEST_ROOT="$(cd "$TEST_ROOT" && pwd)"
  [ "$TEST_ROOT" != "/" ] || die 2 "--test-root 不能是 /"
  for tool in launchctl pmset osascript pgrep pkill; do
    [ -x "$TEST_ROOT/bin/$tool" ] || die 2 "--test-root 缺少可执行桩: $TEST_ROOT/bin/$tool"
  done
  LAUNCHCTL_TOOL="$TEST_ROOT/bin/launchctl"
  PMSET_TOOL="$TEST_ROOT/bin/pmset"
  OSASCRIPT_TOOL="$TEST_ROOT/bin/osascript"
  PGREP_TOOL="$TEST_ROOT/bin/pgrep"
  PKILL_TOOL="$TEST_ROOT/bin/pkill"
  SYS_PREFIX="$TEST_ROOT"
else
  SYS_PREFIX=""
fi

HELPER_DIR="${SYS_PREFIX}/Library/PrivilegedHelperTools"
DAEMON_PATH="$HELPER_DIR/$DAEMON_LABEL"
PLIST_DIR="${SYS_PREFIX}/Library/LaunchDaemons"
PLIST_PATH="$PLIST_DIR/$DAEMON_LABEL.plist"
SUPPORT_DIR="${SYS_PREFIX}/Library/Application Support/ClamAwakeGate"
PIN_PATH="$SUPPORT_DIR/pin.plist"
STATE_PATH="$SUPPORT_DIR/state.plist"
LOG_DIR="${SYS_PREFIX}/Library/Logs/ClamAwakeGate"

# root 属主随机暂存目录（700）：校验/换位/daemon 落盘前的副本都在这里；退出即清理
if [ "$TEST_MODE" = "1" ]; then
  STAGE_PARENT="$TEST_ROOT/tmp"
else
  STAGE_PARENT="/private/var/tmp"
fi
STAGE_DIR=""
RESUME_DESIRED=0
OLD_STATE_VALID=0
OLD_STATE_OWNED=0
OLD_STATE_DESIRED=0
APP_EXEC_REGEX='^/Applications/ClamAwake[.]app/Contents/MacOS/ClamAwake'

# 清理未完成的临时物（不触碰已就位的系统文件）
ATOMIC_TMP=""
cleanup_temps() {
  if [ -n "$ATOMIC_TMP" ] && [ -e "$ATOMIC_TMP" ]; then
    "$RM" -f -- "$ATOMIC_TMP" 2>/dev/null || true
  fi
  if [ -n "$STAGE_DIR" ] && [ -d "$STAGE_DIR" ]; then
    "$RM" -rf -- "$STAGE_DIR" 2>/dev/null || true
  fi
}
trap cleanup_temps EXIT

init_staging() {
  if [ "$TEST_MODE" = "1" ]; then
    "$MKDIR" -p "$STAGE_PARENT" || die 22 "无法创建测试暂存区: $STAGE_PARENT"
    "$CHMOD" 700 "$STAGE_PARENT"
  else
    [ -d "$STAGE_PARENT" ] || die 22 "暂存目录不存在: $STAGE_PARENT"
  fi
  STAGE_DIR="$("$MKTEMP" -d "$STAGE_PARENT/clamawake-gate.XXXXXX")" || die 22 "无法创建 root 暂存目录（${STAGE_PARENT}）"
  "$CHMOD" 700 "$STAGE_DIR" || die 22 "无法设置暂存目录权限: $STAGE_DIR"
  if [ "$TEST_MODE" = "0" ]; then
    "$CHOWN" root:wheel "$STAGE_DIR" || die 22 "无法 chown 暂存目录: $STAGE_DIR"
  fi
}

# ---------- 基础读取 ----------
plist_read() {
  # plist_read <file> <key>；缺失/不可解析时输出空
  "$PLIST_BUDDY" -c "Print :$2" "$1" 2>/dev/null || true
}

xml_escape() {
  "$PRINTF" '%s' "$1" | "$SED" -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

compute_cdhash() {
  local path="$1" out hash
  out="$("$CODESIGN" --display --verbose=4 --arch arm64 "$path" 2>&1)" || die 20 "无法读取 CDHash: $path"
  hash="$("$PRINTF" '%s\n' "$out" | "$SED" -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p' | "$HEAD" -n 1)"
  "$PRINTF" '%s' "$hash" | "$GREP" -Eq '^[0-9a-f]{40}$' || die 20 "CDHash 解析失败（需 40 位小写 hex）: $path"
  "$PRINTF" '%s\n' "$hash"
}

read_old_state() {
  # 读取旧 root state（root 属主；唯一可信的 desired 来源）。设置：
  #   OLD_STATE_EXISTS / OLD_STATE_VALID（两键均可解析为布尔）
  #   OLD_STATE_OWNED（含 state 损坏/缺字段 → 1，安全方向）
  #   OLD_STATE_DESIRED（仅明确 true 才 1）
  OLD_STATE_VALID=0
  OLD_STATE_OWNED=0
  OLD_STATE_DESIRED=0
  [ -f "$STATE_PATH" ] || return 0
  local owned desired owned_ok=0 desired_ok=0
  owned="$(plist_read "$STATE_PATH" gate_owned)"
  desired="$(plist_read "$STATE_PATH" desired)"
  case "$owned" in
    true|1|YES|yes) OLD_STATE_OWNED=1; owned_ok=1 ;;
    false|0|NO|no) OLD_STATE_OWNED=0; owned_ok=1 ;;
    *) OLD_STATE_OWNED=1 ;;   # 损坏/缺失按 owned（安全方向：先撤闸）
  esac
  case "$desired" in
    true|1|YES|yes) OLD_STATE_DESIRED=1; desired_ok=1 ;;
    false|0|NO|no) OLD_STATE_DESIRED=0; desired_ok=1 ;;
    *) OLD_STATE_DESIRED=0 ;;  # 损坏/缺失按 false（不自动恢复）
  esac
  if [ "$owned_ok" = "1" ] && [ "$desired_ok" = "1" ]; then OLD_STATE_VALID=1; fi
  return 0
}

compute_resume_desired() {
  # 评审 I-2：自动恢复授权只在"旧 root state 证明存在经授权的活跃闸持有"时接续：
  #   state 有效 且 desired=true（显式开启未释放）且 gate_owned=true（旧 daemon 当前确实持有闸）。
  # 旧 0.3.11 无 state、残留闸、仅 plugged、App 未运行/仅断开残留 desired（owned=false）→ 0。
  if [ "$OLD_STATE_VALID" = "1" ] && [ "$OLD_STATE_DESIRED" = "1" ] && [ "$OLD_STATE_OWNED" = "1" ]; then
    RESUME_DESIRED=1
  else
    RESUME_DESIRED=0
  fi
}

read_gate_value() {
  local out
  out="$("$PMSET_TOOL" -g 2>/dev/null || true)"
  "$PRINTF" '%s\n' "$out" | "$AWK" '/SleepDisabled/ {print $2; exit}'
}

gate_is_on() {
  [ "$(read_gate_value)" = "1" ]
}

# ---------- 校验 ----------
validate_app_bundle() {
  local app="$1" label="$2"
  local info="$app/Contents/Info.plist"
  local exe="$app/Contents/MacOS/ClamAwake"
  local engine="$app/Contents/Resources/vd-engine"
  local guard="$app/Contents/Resources/Gate/$DAEMON_LABEL"
  local svc="$app/Contents/Resources/Gate/gate-service.sh"
  local ident short build sig dv

  [ -d "$app" ] || die 20 "$label 不存在或不是目录: $app"
  [ ! -L "$app" ] || die 20 "$label 是符号链接，拒绝: $app"
  [ -f "$info" ] || die 20 "$label 缺少 Info.plist: $info"
  [ -f "$exe" ] && [ -x "$exe" ] || die 20 "$label 缺少可执行主程序: $exe"
  [ -f "$engine" ] && [ -x "$engine" ] || die 20 "$label 缺少可执行 vd-engine: $engine"
  [ -f "$guard" ] && [ -x "$guard" ] || die 20 "$label 缺少掌闸守护进程载荷: $guard"
  [ -f "$svc" ] && [ -x "$svc" ] || die 20 "$label 缺少可执行 gate-service.sh: $svc"
  # 关键载荷不得是符号链接（防暂存副本里的链接指向对手可写目标）
  [ ! -L "$info" ] || die 20 "$label Info.plist 是符号链接，拒绝"
  [ ! -L "$exe" ] || die 20 "$label 主程序是符号链接，拒绝"
  [ ! -L "$engine" ] || die 20 "$label vd-engine 是符号链接，拒绝"
  [ ! -L "$guard" ] || die 20 "$label daemon 载荷是符号链接，拒绝"
  [ ! -L "$svc" ] || die 20 "$label gate-service.sh 是符号链接，拒绝"

  ident="$(plist_read "$info" CFBundleIdentifier)"
  [ "$ident" = "$APP_IDENTIFIER" ] || die 20 "$label CFBundleIdentifier=${ident:-空}，期望 $APP_IDENTIFIER"
  short="$(plist_read "$info" CFBundleShortVersionString)"
  [ "$short" = "$APP_VERSION" ] || die 20 "$label CFBundleShortVersionString=${short:-空}，期望 $APP_VERSION"
  build="$(plist_read "$info" CFBundleVersion)"
  [ "$build" = "$BUNDLE_VERSION" ] || die 20 "$label CFBundleVersion=${build:-空}，期望 $BUNDLE_VERSION"

  sig="$("$CODESIGN" --verify --deep --strict --all-architectures "$app" 2>&1)" || die 20 "$label 签名校验失败: $sig"
  dv="$("$CODESIGN" -dv --verbose=4 "$app" 2>&1)" || die 20 "$label 无法读取签名信息: $dv"
  "$PRINTF" '%s\n' "$dv" | "$GREP" -q "^Identifier=$APP_IDENTIFIER\$" || die 20 "$label 签名 Identifier 不是 $APP_IDENTIFIER"
  "$PRINTF" '%s\n' "$dv" | "$GREP" -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || die 20 "$label 未启用 Hardened Runtime（签名 flags 无 runtime）"
}

validate_guard_binary() {
  local guard="$1" label="$2" sig dv
  [ -f "$guard" ] || die 20 "$label 不存在: $guard"
  [ ! -L "$guard" ] || die 20 "$label 是符号链接，拒绝: $guard"
  [ -x "$guard" ] || die 20 "$label 不可执行: $guard"
  sig="$("$CODESIGN" --verify --strict --all-architectures "$guard" 2>&1)" || die 20 "$label 签名校验失败: $sig"
  dv="$("$CODESIGN" -dv --verbose=4 "$guard" 2>&1)" || die 20 "$label 无法读取签名信息: $dv"
  "$PRINTF" '%s\n' "$dv" | "$GREP" -q "^Identifier=$DAEMON_IDENTIFIER\$" || die 20 "$label Identifier 不是 $DAEMON_IDENTIFIER"
  "$PRINTF" '%s\n' "$dv" | "$GREP" -Eq '^CodeDirectory .*flags=0x[0-9a-fA-F]+\([^)]*runtime' || die 20 "$label 未启用 Hardened Runtime（签名 flags 无 runtime）"
}

check_plist_key() {
  local file="$1" key="$2" expected="$3" actual
  actual="$(plist_read "$file" "$key")"
  [ "$actual" = "$expected" ] || die 23 "plist 键 :$key 期望 [$expected]，实际 [${actual:-空}]: $file"
}

# ---------- 原子写 ----------
atomic_write_file() {
  # atomic_write_file <dest> <mode> <content> [plist]
  local dest="$1" mode="$2" content="$3" kind="${4:-}"
  local dir base tmp
  dir="$("$DIRNAME" "$dest")"
  base="$("$BASENAME" "$dest")"
  tmp="$("$MKTEMP" "$dir/.${base}.XXXXXX")" || die 22 "无法在 $dir 创建临时文件"
  ATOMIC_TMP="$tmp"
  ( umask 077; "$PRINTF" '%s\n' "$content" > "$tmp" )
  if [ "$kind" = "plist" ]; then
    "$PLUTIL" -lint "$tmp" >/dev/null 2>&1 || die 22 "生成的 plist 校验失败: $dest"
  fi
  "$CHMOD" "$mode" "$tmp"
  if [ "$TEST_MODE" = "0" ]; then
    "$CHOWN" root:wheel "$tmp"
  fi
  "$MV" -f -- "$tmp" "$dest"
  ATOMIC_TMP=""
}

daemon_plist_xml() {
  "$CAT" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.clamawake.gate</string>
	<key>Program</key>
	<string>/Library/PrivilegedHelperTools/com.clamawake.gate</string>
	<key>UserName</key>
	<string>root</string>
	<key>MachServices</key>
	<dict>
		<key>com.clamawake.gate</key>
		<true/>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ExitTimeOut</key>
	<integer>10</integer>
	<key>ProcessType</key>
	<string>Standard</string>
	<key>StandardOutPath</key>
	<string>/Library/Logs/ClamAwakeGate/stdio.log</string>
	<key>StandardErrorPath</key>
	<string>/Library/Logs/ClamAwakeGate/stdio.log</string>
	<key>AssociatedBundleIdentifiers</key>
	<array>
		<string>com.clamawake.app</string>
	</array>
</dict>
</plist>
PLIST
}

pin_xml() {
  local client_cdhash="$1" client_path="$2" client_version="$3" daemon_cdhash="$4" install_mode="$5" installed_at="$6" install_id="$7"
  "$CAT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>protocol_version</key>
	<integer>${PROTOCOL_VERSION}</integer>
	<key>client_identifier</key>
	<string>${APP_IDENTIFIER}</string>
	<key>client_cdhash</key>
	<string>${client_cdhash}</string>
	<key>client_path</key>
	<string>$(xml_escape "$client_path")</string>
	<key>client_version</key>
	<string>${client_version}</string>
	<key>daemon_identifier</key>
	<string>${DAEMON_IDENTIFIER}</string>
	<key>daemon_cdhash</key>
	<string>${daemon_cdhash}</string>
	<key>daemon_version</key>
	<string>${APP_VERSION}</string>
	<key>installed_at</key>
	<string>${installed_at}</string>
	<key>install_id</key>
	<string>${install_id}</string>
	<key>install_mode</key>
	<string>${install_mode}</string>
</dict>
</plist>
EOF
}

state_xml() {
  local desired="$1" updated_at="$2" bool
  if [ "$desired" = "1" ]; then bool='<true/>'; else bool='<false/>'; fi
  "$CAT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>gate_owned</key>
	<false/>
	<key>desired</key>
	${bool}
	<key>updated_at</key>
	<string>${updated_at}</string>
</dict>
</plist>
EOF
}

write_pin_and_state() {
  # write_pin_and_state <client_cdhash> <client_path> <client_version> <daemon_cdhash> <install_mode> <desired 0|1>
  local client_hash="$1" client_path="$2" client_version="$3" daemon_hash="$4" install_mode="$5" desired="$6"
  local installed_at install_id pin_content state_content
  installed_at="$("$DATE" -u '+%Y-%m-%dT%H:%M:%SZ')"
  install_id="$("$UUIDGEN")"
  pin_content="$(pin_xml "$client_hash" "$client_path" "$client_version" "$daemon_hash" "$install_mode" "$installed_at" "$install_id")"
  state_content="$(state_xml "$desired" "$installed_at")"
  atomic_write_file "$PIN_PATH" 644 "$pin_content" plist
  atomic_write_file "$STATE_PATH" 644 "$state_content" plist
}

# ---------- 目录/服务/进程 ----------
prepare_directories() {
  local d
  for d in "$HELPER_DIR" "$PLIST_DIR" "$SUPPORT_DIR" "$LOG_DIR"; do
    "$MKDIR" -p "$d"
    "$CHMOD" 755 "$d"
    if [ "$TEST_MODE" = "0" ]; then
      "$CHOWN" root:wheel "$d"
    fi
  done
}

clear_gate_and_verify() {
  local out val
  "$PMSET_TOOL" -a disablesleep 0 >/dev/null 2>&1 || die 21 "pmset -a disablesleep 0 执行失败"
  out="$("$PMSET_TOOL" -g 2>/dev/null || true)"
  val="$("$PRINTF" '%s\n' "$out" | "$AWK" '/SleepDisabled/ {print $2; exit}')"
  [ "$val" = "0" ] || die 21 "pmset 0 后核对失败（SleepDisabled=${val:-未知}）"
}

bootout_old_daemon() {
  "$LAUNCHCTL_TOOL" bootout "system/$DAEMON_LABEL" >/dev/null 2>&1 || true
  local i=0
  while [ "$i" -lt 40 ]; do
    if ! "$LAUNCHCTL_TOOL" print "system/$DAEMON_LABEL" >/dev/null 2>&1; then
      return 0
    fi
    "$SLEEP" 0.25
    i=$((i + 1))
  done
  die 22 "旧 $DAEMON_LABEL 未在 10s 内卸载（launchctl print 仍可达）"
}

bootstrap_daemon() {
  local rc=0 i=0
  "$LAUNCHCTL_TOOL" enable "system/$DAEMON_LABEL" >/dev/null 2>&1 || true
  "$LAUNCHCTL_TOOL" bootstrap system "$PLIST_PATH" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    die 22 "launchctl bootstrap 失败（rc=${rc}，plist=${PLIST_PATH}）"
  fi
  while [ "$i" -lt 20 ]; do
    if "$LAUNCHCTL_TOOL" print "system/$DAEMON_LABEL" >/dev/null 2>&1; then
      return 0
    fi
    "$SLEEP" 0.25
    i=$((i + 1))
  done
  die 22 "bootstrap 后 launchctl print 不可达（>5s）"
}

app_is_running() {
  # 只认 /Applications/ClamAwake.app 主可执行体路径（锚定正则；不按进程名误判/误杀）
  "$PGREP_TOOL" -f "$APP_EXEC_REGEX" >/dev/null 2>&1
}

console_uid() {
  "$STAT" -f '%u' /dev/console 2>/dev/null || "$ID" -u
}

stop_running_app() {
  app_is_running || return 0
  local uid i
  uid="$(console_uid)"
  # 旧 App 优雅退出（在登录用户的 GUI 会话里发 quit）；失败则逐级升级
  "$LAUNCHCTL_TOOL" asuser "$uid" "$OSASCRIPT_TOOL" -e 'quit app "ClamAwake"' >/dev/null 2>&1 || true
  i=0
  while [ "$i" -lt 40 ]; do
    app_is_running || return 0
    "$SLEEP" 0.25
    i=$((i + 1))
  done
  "$PKILL_TOOL" -TERM -f "$APP_EXEC_REGEX" >/dev/null 2>&1 || true
  i=0
  while [ "$i" -lt 12 ]; do
    app_is_running || return 0
    "$SLEEP" 0.25
    i=$((i + 1))
  done
  "$PKILL_TOOL" -KILL -f "$APP_EXEC_REGEX" >/dev/null 2>&1 || true
  i=0
  while [ "$i" -lt 8 ]; do
    app_is_running || return 0
    "$SLEEP" 0.25
    i=$((i + 1))
  done
  die 21 "旧 ClamAwake 进程无法停止（quit/SIGTERM/SIGKILL 后仍在运行）"
}

# ---------- 安装件写入 ----------
chown_tree_safe() {
  # 不跟随符号链接的 chown：根目录 + find -P + chown -h（防 symlink 逃逸）
  local root="$1" owner="$2"
  "$CHOWN" -h "$owner" "$root" || return 1
  "$FIND" -P "$root" -exec "$CHOWN" -h "$owner" {} + || return 1
  return 0
}

stage_app_copy() {
  # 评审 I-3：把用户路径的 App 整包复制到 root 属主随机暂存目录；
  # 之后的签名/版本/CDHash 校验、载荷提取、App 换位都只用这份 root 属主副本。
  local src="$1" dest="$2" label="$3"
  [ -d "$src" ] || die 20 "$label 不存在或不是目录: $src"
  [ ! -L "$src" ] || die 20 "$label 是符号链接，拒绝: $src"
  "$DITTO" "$src" "$dest" || die 22 "复制 $label 到 root 暂存区失败: $src"
  if [ "$TEST_MODE" = "0" ]; then
    chown_tree_safe "$dest" root:wheel || die 22 "chown 暂存 App 失败: $dest"
  fi
}

install_daemon_payload() {
  # install_daemon_payload <root 暂存区内 App 的 daemon 载荷>；从 root 属主副本复验后落盘
  local payload="$1" payload_hash final
  [ -f "$payload" ] || die 22 "daemon 载荷不存在: $payload"
  [ ! -L "$payload" ] || die 22 "daemon 载荷是符号链接，拒绝: $payload"
  final="$STAGE_DIR/daemon.final"
  "$RM" -f -- "$final"
  "$CP" "$payload" "$final" || die 22 "复制 daemon 到 root 暂存区失败"
  "$CHMOD" 755 "$final" || die 22 "chmod daemon 暂存副本失败"
  if [ "$TEST_MODE" = "0" ]; then
    "$CHOWN" root:wheel "$final" || die 22 "chown daemon 暂存副本失败"
  fi
  # 评审 I-3：对"实际将落盘"的 root 属主副本重新完整验签（不只是复制前后自算 hash 相等）
  validate_guard_binary "$final" "daemon 落盘副本"
  payload_hash="$(compute_cdhash "$final")"
  "$MV" -f -- "$final" "$DAEMON_PATH" || die 22 "daemon 就位失败: $DAEMON_PATH"
  DAEMON_CDHASH="$(compute_cdhash "$DAEMON_PATH")"
  [ "$DAEMON_CDHASH" = "$payload_hash" ] || die 22 "daemon 就位后 CDHash 与暂存副本不一致"
  validate_guard_binary "$DAEMON_PATH" "已安装 daemon"
}

install_app_replacing_target() {
  # install_app_replacing_target <root 暂存区内 new.app> <target>；设置 CD_INSTALLED，必要时回滚
  # 评审 I-3：备份/换位全部在 root 属主随机暂存目录内完成，不在 /Applications 用 .new.$$/.old.$$
  local staged="$1" target="$2" parent old cd_target user
  parent="$("$DIRNAME" "$target")"
  if [ ! -d "$parent" ]; then
    if [ "$TEST_MODE" = "1" ]; then
      "$MKDIR" -p "$parent"
    else
      die 22 "目标目录不存在: $parent"
    fi
  fi
  old="$STAGE_DIR/old.app"
  "$RM" -rf -- "$old" 2>/dev/null || true
  if [ -e "$target" ]; then
    "$MV" -- "$target" "$old" || die 22 "旧 App 移入 root 暂存区失败: $target"
  fi
  if ! "$MV" -- "$staged" "$target"; then
    if [ -e "$old" ]; then "$MV" -- "$old" "$target" 2>/dev/null || true; fi
    die 22 "新 App 就位失败: $target"
  fi
  if [ "$TEST_MODE" = "0" ]; then
    user="$("$STAT" -f '%Su' /dev/console 2>/dev/null || "$ID" -un)"
    chown_tree_safe "$target" "$user:admin" || die 22 "chown 新 App 失败: $target"
  fi
  # 旧 App 备份留在 root 属主暂存区（700），随脚本退出清理
  cd_target="$(compute_cdhash "$target")"
  if [ "$cd_target" != "$CD_STAGED" ]; then
    if [ -e "$old" ]; then
      "$RM" -rf -- "$target" 2>/dev/null || true
      "$MV" -- "$old" "$target" 2>/dev/null || true
    fi
    die 23 "安装后目标 App CDHash 与 staged 不一致（期望 ${CD_STAGED}，实际 ${cd_target}）"
  fi
  CD_INSTALLED="$cd_target"
}

verify_installation() {
  # verify_installation <已安装 App 路径> <期望 desired 0|1>
  local app="$1" expected_desired="$2"
  local client_hash daemon_hash st_owned st_desired gate_val
  "$LAUNCHCTL_TOOL" print "system/$DAEMON_LABEL" >/dev/null 2>&1 || die 23 "launchctl print system/$DAEMON_LABEL 不可达"
  "$PLUTIL" -lint "$PLIST_PATH" >/dev/null 2>&1 || die 23 "plist 校验失败: $PLIST_PATH"
  "$PLUTIL" -lint "$PIN_PATH" >/dev/null 2>&1 || die 23 "pin 校验失败: $PIN_PATH"
  "$PLUTIL" -lint "$STATE_PATH" >/dev/null 2>&1 || die 23 "state 校验失败: $STATE_PATH"

  validate_guard_binary "$DAEMON_PATH" "已安装 daemon"
  client_hash="$(compute_cdhash "$app")"
  daemon_hash="$(compute_cdhash "$DAEMON_PATH")"
  [ "$(plist_read "$PIN_PATH" client_cdhash)" = "$client_hash" ] || die 23 "pin.client_cdhash 与 App 磁盘 hash 不一致"
  [ "$(plist_read "$PIN_PATH" daemon_cdhash)" = "$daemon_hash" ] || die 23 "pin.daemon_cdhash 与 daemon 磁盘 hash 不一致"
  [ "$(plist_read "$PIN_PATH" protocol_version)" = "$PROTOCOL_VERSION" ] || die 23 "pin.protocol_version 不符"
  [ "$(plist_read "$PIN_PATH" client_identifier)" = "$APP_IDENTIFIER" ] || die 23 "pin.client_identifier 不符"
  [ "$(plist_read "$PIN_PATH" daemon_identifier)" = "$DAEMON_IDENTIFIER" ] || die 23 "pin.daemon_identifier 不符"
  [ "$(plist_read "$PIN_PATH" client_version)" = "$APP_VERSION" ] || die 23 "pin.client_version 不符"
  [ "$(plist_read "$PIN_PATH" daemon_version)" = "$APP_VERSION" ] || die 23 "pin.daemon_version 不符"
  [ "$(plist_read "$PIN_PATH" install_mode)" = "$3" ] || die 23 "pin.install_mode 不符"
  local pin_id pin_at
  pin_id="$(plist_read "$PIN_PATH" install_id)"
  pin_at="$(plist_read "$PIN_PATH" installed_at)"
  [ -n "$pin_id" ] || die 23 "pin.install_id 为空"
  [ -n "$pin_at" ] || die 23 "pin.installed_at 为空"

  check_plist_key "$PLIST_PATH" "Label" "$DAEMON_LABEL"
  check_plist_key "$PLIST_PATH" "Program" "/Library/PrivilegedHelperTools/$DAEMON_LABEL"
  check_plist_key "$PLIST_PATH" "UserName" "root"
  check_plist_key "$PLIST_PATH" "RunAtLoad" "true"
  check_plist_key "$PLIST_PATH" "KeepAlive:SuccessfulExit" "false"
  check_plist_key "$PLIST_PATH" "MachServices:$DAEMON_LABEL" "true"
  check_plist_key "$PLIST_PATH" "ExitTimeOut" "10"
  check_plist_key "$PLIST_PATH" "ProcessType" "Standard"
  check_plist_key "$PLIST_PATH" "StandardOutPath" "/Library/Logs/ClamAwakeGate/stdio.log"
  check_plist_key "$PLIST_PATH" "StandardErrorPath" "/Library/Logs/ClamAwakeGate/stdio.log"

  st_owned="$(plist_read "$STATE_PATH" gate_owned)"
  st_desired="$(plist_read "$STATE_PATH" desired)"
  [ "$st_owned" = "false" ] || die 23 "state.gate_owned 应为 false（实际 ${st_owned:-空}）"
  if [ "$expected_desired" = "1" ]; then
    [ "$st_desired" = "true" ] || die 23 "state.desired 应为 true（实际 ${st_desired:-空}）"
  else
    [ "$st_desired" = "false" ] || die 23 "state.desired 应为 false（实际 ${st_desired:-空}）"
  fi
  # 评审 I-4：安装/换装后必须回到安全态——核对实际 pmset 读数（期望 0）
  gate_val="$(read_gate_value)"
  [ "$gate_val" = "0" ] || die 23 "安装后 SleepDisabled 应为 0（实际 ${gate_val:-未知}）"
}

# ---------- 子命令 ----------
cmd_install() {
  [ -n "$APP_ARG" ] || die 2 "install 需要 --app <App路径>"
  reject_newline "$APP_ARG" "--app"
  require_absolute "$APP_ARG" "--app"
  local app="$APP_ARG" client_version
  init_staging
  # 评审 I-3：先整包复制到 root 属主暂存区；校验/取载荷只对副本做（消除校验-拷贝 TOCTOU）
  local staged_app="$STAGE_DIR/app"
  stage_app_copy "$app" "$staged_app" "App"
  validate_app_bundle "$staged_app" "App"
  local guard="$staged_app/Contents/Resources/Gate/$DAEMON_LABEL"
  validate_guard_binary "$guard" "daemon 载荷"
  CD_CLIENT="$(compute_cdhash "$staged_app")"
  client_version="$(plist_read "$staged_app/Contents/Info.plist" CFBundleShortVersionString)"

  # 评审 I-2/I-4：root 自读旧 root state 与实际 pmset；不采信 --desired/--was-gate-on/status
  read_old_state
  compute_resume_desired
  if gate_is_on || [ "$OLD_STATE_OWNED" = "1" ]; then
    clear_gate_and_verify
  fi

  prepare_directories
  bootout_old_daemon
  install_daemon_payload "$guard"
  atomic_write_file "$PLIST_PATH" 644 "$(daemon_plist_xml)" plist
  write_pin_and_state "$CD_CLIENT" "$app/Contents/MacOS/ClamAwake" "$client_version" "$DAEMON_CDHASH" "in-app" "$RESUME_DESIRED"
  bootstrap_daemon
  verify_installation "$app" "$RESUME_DESIRED" "in-app"
  "$PRINTF" 'gate_install=ok version=%s daemon=%s protocol=%s install_mode=in-app resume_desired=%s\n' "$APP_VERSION" "$DAEMON_CDHASH" "$PROTOCOL_VERSION" "$RESUME_DESIRED"
}

cmd_replace() {
  [ -n "$STAGED_ARG" ] || die 2 "replace 需要 --staged-app <App路径>"
  [ -n "$TARGET_ARG" ] || die 2 "replace 需要 --target /Applications/ClamAwake.app"
  reject_newline "$STAGED_ARG" "--staged-app"
  reject_newline "$TARGET_ARG" "--target"
  require_absolute "$STAGED_ARG" "--staged-app"
  require_absolute "$TARGET_ARG" "--target"
  local staged="$STAGED_ARG" target target_ident client_version
  if [ "$TEST_MODE" = "1" ]; then
    case "$TARGET_ARG" in
      /Applications/ClamAwake.app) target="$TEST_ROOT/Applications/ClamAwake.app" ;;
      "$TEST_ROOT/Applications/ClamAwake.app") target="$TARGET_ARG" ;;
      *) die 20 "test-root 模式下 --target 只接受 /Applications/ClamAwake.app（映射到测试根）: $TARGET_ARG" ;;
    esac
  else
    [ "$TARGET_ARG" = "$DEFAULT_TARGET" ] || die 20 "--target 只接受 $DEFAULT_TARGET: $TARGET_ARG"
    target="$TARGET_ARG"
  fi

  init_staging
  # 评审 I-3：staged App 先整包复制到 root 属主暂存区，再对副本校验；换位只用该副本
  local staged_app="$STAGE_DIR/new.app"
  stage_app_copy "$staged" "$staged_app" "staged App"
  validate_app_bundle "$staged_app" "staged App"
  local guard="$staged_app/Contents/Resources/Gate/$DAEMON_LABEL"
  validate_guard_binary "$guard" "daemon 载荷"
  CD_STAGED="$(compute_cdhash "$staged_app")"
  # 先把已校验副本的 daemon 载荷单独留一份 root 属主副本：App 换位后仍从 root 副本安装（防换位后从用户可写目标再取）
  local staged_payload="$STAGE_DIR/daemon.src"
  "$CP" "$guard" "$staged_payload" || die 22 "复制 daemon 载荷到 root 暂存区失败"
  "$CHMOD" 755 "$staged_payload" || die 22 "chmod daemon 源副本失败"
  if [ "$TEST_MODE" = "0" ]; then
    "$CHOWN" root:wheel "$staged_payload" || die 22 "chown daemon 源副本失败"
  fi

  # 目标检查在任何写入/撤闸之前
  [ ! -L "$target" ] || die 20 "安装目标是符号链接，拒绝: $target"
  if [ -e "$target" ]; then
    [ -d "$target" ] || die 20 "安装目标已存在但不是 App 目录: $target"
    target_ident="$(plist_read "$target/Contents/Info.plist" CFBundleIdentifier)"
    [ "$target_ident" = "$APP_IDENTIFIER" ] || die 20 "安装目标已存在且不是 ClamAwake（CFBundleIdentifier=${target_ident:-无}），拒绝覆盖: $target"
  fi

  # 评审 I-2/I-4：root 自读旧 root state 与实际 pmset；旧 0.3.11 无 state → resume_desired=0
  read_old_state
  compute_resume_desired
  if gate_is_on || [ "$OLD_STATE_OWNED" = "1" ]; then
    clear_gate_and_verify
  fi

  stop_running_app
  bootout_old_daemon
  install_app_replacing_target "$staged_app" "$target"
  prepare_directories
  install_daemon_payload "$staged_payload"
  atomic_write_file "$PLIST_PATH" 644 "$(daemon_plist_xml)" plist
  client_version="$(plist_read "$target/Contents/Info.plist" CFBundleShortVersionString)"
  write_pin_and_state "$CD_INSTALLED" "$target/Contents/MacOS/ClamAwake" "$client_version" "$DAEMON_CDHASH" "install.sh" "$RESUME_DESIRED"
  bootstrap_daemon
  verify_installation "$target" "$RESUME_DESIRED" "install.sh"
  "$PRINTF" 'gate_install=ok version=%s daemon=%s protocol=%s install_mode=install.sh resume_desired=%s\n' "$APP_VERSION" "$DAEMON_CDHASH" "$PROTOCOL_VERSION" "$RESUME_DESIRED"
}

cmd_uninstall() {
  local path
  read_old_state
  if gate_is_on || [ "$OLD_STATE_OWNED" = "1" ]; then
    clear_gate_and_verify
  fi
  if [ "$STOP_APP" = "1" ]; then
    stop_running_app
  fi
  bootout_old_daemon
  if [ -e "$PLIST_PATH" ]; then "$RM" -f -- "$PLIST_PATH" || die 22 "删除 plist 失败: $PLIST_PATH"; fi
  if [ -e "$DAEMON_PATH" ]; then "$RM" -f -- "$DAEMON_PATH" || die 22 "删除 daemon 失败: $DAEMON_PATH"; fi
  if [ -e "$SUPPORT_DIR" ]; then "$RM" -rf -- "$SUPPORT_DIR" || die 22 "删除 pin/state 目录失败: $SUPPORT_DIR"; fi
  if [ -e "$LOG_DIR" ]; then "$RM" -rf -- "$LOG_DIR" || die 22 "删除日志目录失败: $LOG_DIR"; fi
  "$LAUNCHCTL_TOOL" print "system/$DAEMON_LABEL" >/dev/null 2>&1 && die 23 "卸载后 launchctl print 仍可达"
  for path in "$PLIST_PATH" "$DAEMON_PATH" "$SUPPORT_DIR" "$LOG_DIR"; do
    [ ! -e "$path" ] || die 23 "卸载后仍残留: $path"
  done
  [ "$(read_gate_value)" = "0" ] || die 23 "卸载后 SleepDisabled 应为 0（实际 $(read_gate_value)）"
  "$PRINTF" 'gate_uninstall=ok version=%s\n' "$APP_VERSION"
}

cmd_verify() {
  [ -n "$APP_ARG" ] || die 2 "verify 需要 --app <App路径>"
  reject_newline "$APP_ARG" "--app"
  require_absolute "$APP_ARG" "--app"
  local app="$APP_ARG" client_hash daemon_hash owned desired
  validate_app_bundle "$app" "App"
  [ -f "$PLIST_PATH" ] || die 23 "缺少 plist: $PLIST_PATH"
  [ -f "$DAEMON_PATH" ] || die 23 "缺少 daemon: $DAEMON_PATH"
  [ -f "$PIN_PATH" ] || die 23 "缺少 pin: $PIN_PATH"
  [ -f "$STATE_PATH" ] || die 23 "缺少 state: $STATE_PATH"
  "$PLUTIL" -lint "$PLIST_PATH" >/dev/null 2>&1 || die 23 "plist 无效: $PLIST_PATH"
  "$PLUTIL" -lint "$PIN_PATH" >/dev/null 2>&1 || die 23 "pin 无效: $PIN_PATH"
  "$PLUTIL" -lint "$STATE_PATH" >/dev/null 2>&1 || die 23 "state 无效: $STATE_PATH"
  validate_guard_binary "$DAEMON_PATH" "已安装 daemon"
  client_hash="$(compute_cdhash "$app")"
  daemon_hash="$(compute_cdhash "$DAEMON_PATH")"
  [ "$(plist_read "$PIN_PATH" client_cdhash)" = "$client_hash" ] || die 23 "pin.client_cdhash 与 --app 不一致"
  [ "$(plist_read "$PIN_PATH" daemon_cdhash)" = "$daemon_hash" ] || die 23 "pin.daemon_cdhash 与已安装 daemon 不一致"
  [ "$(plist_read "$PIN_PATH" protocol_version)" = "$PROTOCOL_VERSION" ] || die 23 "pin.protocol_version 不符"
  [ "$(plist_read "$PIN_PATH" client_identifier)" = "$APP_IDENTIFIER" ] || die 23 "pin.client_identifier 不符"
  [ "$(plist_read "$PIN_PATH" daemon_identifier)" = "$DAEMON_IDENTIFIER" ] || die 23 "pin.daemon_identifier 不符"
  check_plist_key "$PLIST_PATH" "Label" "$DAEMON_LABEL"
  check_plist_key "$PLIST_PATH" "Program" "/Library/PrivilegedHelperTools/$DAEMON_LABEL"
  check_plist_key "$PLIST_PATH" "UserName" "root"
  check_plist_key "$PLIST_PATH" "RunAtLoad" "true"
  check_plist_key "$PLIST_PATH" "KeepAlive:SuccessfulExit" "false"
  check_plist_key "$PLIST_PATH" "MachServices:$DAEMON_LABEL" "true"
  owned="$(plist_read "$STATE_PATH" gate_owned)"
  desired="$(plist_read "$STATE_PATH" desired)"
  case "$owned" in true|false) ;; *) die 23 "state.gate_owned 非布尔: ${owned:-空}" ;; esac
  case "$desired" in true|false) ;; *) die 23 "state.desired 非布尔: ${desired:-空}" ;; esac
  "$PRINTF" 'gate_verify=ok version=%s app_cdhash=%s daemon_cdhash=%s\n' "$APP_VERSION" "$client_hash" "$daemon_hash"
}

case "$SUBCOMMAND" in
  install) cmd_install ;;
  replace) cmd_replace ;;
  uninstall) cmd_uninstall ;;
  verify) cmd_verify ;;
  "") usage >&2; die 2 "缺少子命令" ;;
esac
