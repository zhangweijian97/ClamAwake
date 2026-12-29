#!/bin/bash
# ClamAwake 开关免密 B — 掌闸服务真集成 e2e（设计单 §9.1–9.4，场景 1–21）
# 用法：bash shell/Tests/Integration/gate-service-e2e.sh
# 前提：已跑 scripts/build-app.sh（dist/ClamAwake.app 0.4.0）；建议先跑 swift test 与 gate-install-test.sh。
# 隔离：全部在 /tmp 临时目录——测试 App 副本（改 bundle id + runtime 重签）、测试 host（runtime 签名
#       identifier=com.clamawake.gate）、独立控制端口、测试 Mach 服务名 com.clamawake.gate.test.<pid>、
#       gui 域 LaunchAgent（不碰 system 域）、tmp pin/state/log、假闸文件。
#       **不碰** /Applications、/Library、真实 pmset、生产 ClamAwake；不使用生产 bundle id / 生产 Mach 服务名。
# 引擎：全部自动化场景使用假引擎 stub（CLAMAWAKE_TEST_ENGINE_PATH=GateTestSupport/fake-engine.sh +
#       CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING=1）——App 不建虚拟屏、不查询 CoreGraphics/WindowServer，
#       **绝不启动真实 vd-engine/--mirror-main**（真实 vd-engine 虚拟屏存在 ColorSync/WindowServer 泄漏风险）。
#       真实引擎/建屏/合盖由 §9.6 实机验收覆盖（标注「实机验收，不入自动化」），不在本脚本内。
# C-1（测试钩子门禁）：负例（symlink/裸路径 bundleID=nil、bundleID≠codeID、生产 id）由 GateEnvironmentTests
#       的 202 单测（testCodeSigningBindingRegressionCases 等）与评审独立复验覆盖；本脚本**不**启动 symlink/裸路径
#       测试 App（钩子失效后会回退默认生产控制端口/pin/日志路径，存在触碰生产风险），只在场景 1 静态核对
#       测试 App 的 codesign identifier == bundle id（门禁正例绑定）与生产 App identifier。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
# shellcheck source=GateTestSupport/GateTestSupport.sh
source "$HERE/GateTestSupport/GateTestSupport.sh"

SRC_APP="$ROOT/dist/ClamAwake.app"
SRC_HOST="$ROOT/shell/.build/release/ClamAwakeGateTestHost"
SRC_PROBE="$HERE/probe.swift"
SRC_XPC_PROBE="$HERE/GateTestSupport/gate-xpc-probe.swift"

UID_NUM="$(id -u)"
BUNDLE_ID="com.clamawake.app.e2e.gate"
OTHER_BUNDLE_ID="com.clamawake.app.e2e.gate.other"
DOMAIN="$BUNDLE_ID"
SVC="com.clamawake.gate.test.$$"
LABEL="$SVC"
PORT="com.clamawake.app.e2e.control.$$"
PORT_B="com.clamawake.app.e2e.control.b.$$"

[ -d "$SRC_APP" ] || { echo "ABORT: 缺少 dist/ClamAwake.app，请先跑 scripts/build-app.sh"; exit 1; }
[ -x "$SRC_HOST" ] || { echo "ABORT: 缺少 ${SRC_HOST}（请先 swift build --package-path shell -c release --product ClamAwakeGateTestHost）"; exit 1; }
if /bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1; then
    echo "ABORT: 系统域已加载 com.clamawake.gate（疑似生产掌闸服务已安装）；集成测试不碰系统域，拒绝运行"
    exit 1
fi

# 单实例锁（e2e 与 auto-stop 共用）：并发实例会互踩固定 defaults 域 / 全局 pkill / 生产快照
LOCK_DIR="/tmp/clamawake-gate-e2e.lock"
acquire_lock() {
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        echo "$$" > "$LOCK_DIR/pid"
        return 0
    fi
    local holder=""
    [ -f "$LOCK_DIR/pid" ] && holder="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    if [ -z "$holder" ]; then
        sleep 0.2
        holder="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    fi
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
        echo "ABORT: 另有 e2e 运行中（pid ${holder}，锁 ${LOCK_DIR}），勿并发；确认无进程后可手动 rmdir ${LOCK_DIR}" >&2
        return 1
    fi
    # 陈旧锁：持有进程已不在 → 清理后重试一次
    echo "注：清理陈旧锁 ${LOCK_DIR}（pid=${holder:-unknown} 已不在）" >&2
    rm -rf "$LOCK_DIR"
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        echo "$$" > "$LOCK_DIR/pid"
        return 0
    fi
    echo "ABORT: 另有 e2e 运行中（无法获取锁 ${LOCK_DIR}），勿并发" >&2
    return 1
}
release_lock() {
    local holder=""
    [ -f "$LOCK_DIR/pid" ] && holder="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    if [ "$holder" = "$$" ] || [ -z "$holder" ]; then rm -rf "$LOCK_DIR"; fi
}
acquire_lock || exit 1

snapshot_production
echo "== 生产环境测试前快照 =="
echo "  pmset: ${PROD_PMSET_BEFORE:-<空>}"
echo "  ClamAwake pids: ${PROD_APP_PID_BEFORE:-<无>}；生产 vd-engine pids: ${PROD_ENGINE_PID_BEFORE:-<无>}"
echo "  /Applications/ClamAwake.app mtime=${PROD_APP_MTIME_BEFORE} hash=${PROD_APP_HASH_BEFORE}"
echo "  system/com.clamawake.gate=${PROD_SYSTEM_JOB_BEFORE}；/Library 命中=${PROD_LIB_BEFORE:-<无>}"

TMP="$(mktemp -d /tmp/clamawake-gate-e2e.XXXXXX)"
APP="$TMP/ClamAwakeE2E.app"
APPBIN="$APP/Contents/MacOS/ClamAwake"
OTHER_APP="$TMP/ClamAwakeE2E-other.app"
OTHER_BIN="$OTHER_APP/Contents/MacOS/ClamAwake"
HOST="$TMP/ClamAwakeGateTestHost"
PIN="$TMP/pin.plist"
NO_PIN="$TMP/no-such-pin.plist"
STATE_DIR="$TMP/state"
GATE_FILE="$TMP/gatefile"
GATE_LOG="$TMP/logs/gate.log"
HOST_OUT="$TMP/logs/host.out"
HOST_ERR="$TMP/logs/host.err"
HOST_PLIST="$TMP/launchagent.plist"
PROBE_DIR="$TMP/probes"
PROBE_BIN="$PROBE_DIR/probe"
XPC_PROBE="$PROBE_DIR/gate-xpc-probe"
XPC_WRONG_ID="$PROBE_DIR/gate-xpc-wrong-id"
XPC_WRONG_CDHASH="$PROBE_DIR/gate-xpc-wrong-cdhash"
XPC_UNSIGNED="$PROBE_DIR/gate-xpc-unsigned"
FAKE_ENGINE="$TMP/fake-engine"
DEFERRED_ENGINE="$TMP/fake-engine-deferred"
DEFERRED_ENGINE_SRC="$TMP/fake-engine-deferred-src"
ENGINE_FOR_APP=""
APP_LOG_DIR="$TMP/logs/init"
SHELL_LOG=""
APP_PID=""
APP_PID_B=""
CRASH_KIDS=""
GATE_MARK=0
CLI_OUT=""
CLI_RC=0
CLI_PORT=""
STATUS=""

mkdir -p "$TMP/logs" "$STATE_DIR" "$PROBE_DIR" "$APP_LOG_DIR"

cleanup_all() {
    set +e
    /bin/launchctl bootout "gui/$UID_NUM/$LABEL" >/dev/null 2>&1
    local base pids p kids
    for base in "$APP" "$OTHER_APP"; do
        pids="$(pgrep -f "$base/Contents/MacOS/ClamAwake" 2>/dev/null || true)"
        for p in $pids; do
            kids="$(pgrep -P "$p" 2>/dev/null || true)"
            [ -n "$kids" ] && kill -TERM $kids 2>/dev/null
        done
    done
    sleep 0.25
    pkill -TERM -f "$FAKE_ENGINE" 2>/dev/null
    pkill -TERM -f "$FAKE_ENGINE" 2>/dev/null
    sleep 0.35
    for base in "$APP" "$OTHER_APP"; do
        pkill -KILL -f "$base/Contents/MacOS/ClamAwake" 2>/dev/null
        pkill -KILL -f "$FAKE_ENGINE" 2>/dev/null
    done
    pkill -KILL -x ClamAwakeGateTestHost 2>/dev/null
    if [ "${E2E_KEEP:-0}" = "1" ]; then
        echo "[E2E_KEEP] 保留测试临时目录：$TMP"
        release_lock
        return 0
    fi
    defaults delete "$DOMAIN" >/dev/null 2>&1
    defaults delete "$OTHER_BUNDLE_ID" >/dev/null 2>&1
    if [ -n "${TMP:-}" ]; then
        case "$TMP" in
            /tmp/clamawake-gate-e2e.*) rm -rf "$TMP" ;;
        esac
    fi
    release_lock
    return 0
}
trap cleanup_all EXIT

# ---------- 通用小工具 ----------

mark_gate() {
    GATE_MARK=$(wc -l < "$GATE_LOG" 2>/dev/null | tr -d ' ' || true)
    [ -n "$GATE_MARK" ] || GATE_MARK=0
}
gate_since_mark() { tail -n +$((GATE_MARK + 1)) "$GATE_LOG" 2>/dev/null || true; }

expect_gate() { assert_eq "$(gate_value)" "$1" "$2"; }
expect_state() { assert_eq "$(state_bool "$1")" "$2" "$3"; }
resume_key_bool() {
    local v
    v="$(defaults read "$DOMAIN" resumeKeepAliveOnLaunch 2>/dev/null || echo missing)"
    case "$v" in
        1|true|TRUE|YES) echo true ;;
        0|false|FALSE|NO|missing) echo false ;;
        *) echo "$v" ;;
    esac
}
expect_resume_key() { assert_eq "$(resume_key_bool)" "$1" "$2"; }
expect_shell_contains() { assert_file_contains "$SHELL_LOG" "$1" "$2"; }
expect_shell_not_contains() { assert_file_not_contains "$SHELL_LOG" "$1" "$2"; }
expect_gate_since_contains() {
    local needle="$1" label="$2" text
    text="$(gate_since_mark)"
    assert_contains "$text" "$needle" "$label"
}
expect_gate_since_not_contains() {
    local needle="$1" label="$2" text
    text="$(gate_since_mark)"
    assert_not_contains "$text" "$needle" "$label"
}

pid_alive() {
    local p="$1" st
    kill -0 "$p" 2>/dev/null || return 1
    st="$(ps -p "$p" -o stat= 2>/dev/null | tr -d ' ' || true)"
    case "$st" in Z*|"") return 1 ;; *) return 0 ;; esac
}

wait_pid_gone() { # <pid> <seconds>
    local pid="$1" secs="$2" i
    for i in $(seq 1 $((secs * 10))); do
        pid_alive "$pid" || return 0
        sleep 0.1
    done
    return 1
}

now_sec() { perl -MTime::HiRes=time -e 'printf "%.3f", time'; }

probe_send() { # <port> <command...>
    local port="$1"; shift
    CLAMAWAKE_TEST_PORT="$port" "$PROBE_BIN" "$@" 2>/dev/null || true
}
send() { probe_send "$PORT" "$@"; }
send_b() { probe_send "$PORT_B" "$@"; }

wait_status() { # <regex> <seconds> [port]
    local pattern="$1" secs="$2" port="${3:-$PORT}" i s
    LAST_STATUS=""
    for i in $(seq 1 $((secs * 4))); do
        s="$(probe_send "$port" status)"
        LAST_STATUS="$s"
        if printf '%s' "$s" | grep -qE -- "$pattern"; then return 0; fi
        sleep 0.25
    done
    return 1
}

wait_app_ready() { # <port> <logdir>
    local port="$1" logdir="$2" i s
    for i in $(seq 1 60); do
        s="$(probe_send "$port" status)"
        if printf '%s' "$s" | grep -q '^phase='; then sleep 0.15; return 0; fi
        sleep 0.25
    done
    echo "  APP 未就绪；pid=$APP_PID"
    ps -p "$APP_PID" -o pid,stat,etime,command 2>/dev/null || true
    echo "  app.err:"; tail -10 "$logdir/app.err" 2>/dev/null || true
    echo "  app.out:"; tail -10 "$logdir/app.out" 2>/dev/null || true
    return 1
}

launch_process() { # port confirm pin gfile logdir battery onbattery thermal [bin]
    local port="$1" confirm="$2" pin="$3" gfile="$4" logdir="$5"
    local pct="${6:-100}" onbatt="${7:-0}" thermal="${8:-nominal}" bin="${9:-$APPBIN}"
    local eng="$FAKE_ENGINE"
    [ -n "$ENGINE_FOR_APP" ] && eng="$ENGINE_FOR_APP"
    mkdir -p "$logdir"
    env CLAMAWAKE_TEST_PORT="$port" \
        CLAMAWAKE_TEST_GATE_SERVICE="$SVC" \
        CLAMAWAKE_TEST_GATE_PIN="$pin" \
        CLAMAWAKE_TEST_GATE_FILE="$gfile" \
        CLAMAWAKE_TEST_GATE_CONFIRM="$confirm" \
        CLAMAWAKE_TEST_LOG_DIR="$logdir" \
        CLAMAWAKE_TEST_SLEEP_GUARD="off" \
        CLAMAWAKE_TEST_BATTERY_PERCENT="$pct" \
        CLAMAWAKE_TEST_ON_BATTERY="$onbatt" \
        CLAMAWAKE_TEST_THERMAL="$thermal" \
        CLAMAWAKE_TEST_ENGINE_PATH="$eng" \
        CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING="1" \
        "$bin" >"$logdir/app.out" 2>"$logdir/app.err" &
    APP_PID=$!
}

force_cleanup_app() {
    local bases=("$APP" "$OTHER_APP") base pids p kids
    for base in "${bases[@]}"; do
        pids="$(pgrep -f "$base/Contents/MacOS/ClamAwake" 2>/dev/null || true)"
        for p in $pids; do
            kids="$(pgrep -P "$p" 2>/dev/null || true)"
            [ -n "$kids" ] && kill -TERM $kids 2>/dev/null || true
        done
    done
    sleep 0.25
    for base in "${bases[@]}"; do
        pkill -TERM -f "$FAKE_ENGINE" 2>/dev/null || true
    done
    sleep 0.35
    for base in "${bases[@]}"; do
        pkill -KILL -f "$base/Contents/MacOS/ClamAwake" 2>/dev/null || true
        pkill -KILL -f "$FAKE_ENGINE" 2>/dev/null || true
    done
    wait 2>/dev/null || true
    APP_PID=""
    APP_PID_B=""
    sleep 0.15
}

reset_app_env() {
    APP_CONFIRM="allow"
    APP_BATTERY=100
    APP_ON_BATTERY=0
    APP_THERMAL=nominal
    APP_PIN="$PIN"
    APP_GATE_FILE="$GATE_FILE"
    APP_PORT="$PORT"
    ENGINE_FOR_APP=""
}

launch_app() { # <tag>
    local tag="$1"
    force_cleanup_app
    local logdir="$TMP/logs/$tag"
    rm -rf "$logdir"
    APP_LOG_DIR="$logdir"
    SHELL_LOG="$logdir/shell.log"
    launch_process "$APP_PORT" "$APP_CONFIRM" "$APP_PIN" "$APP_GATE_FILE" "$logdir" "$APP_BATTERY" "$APP_ON_BATTERY" "$APP_THERMAL"
    wait_app_ready "$APP_PORT" "$logdir"
}

kill_app_9() {
    local pid="$APP_PID" i
    [ -n "$pid" ] || return 1
    CRASH_KIDS="$(pgrep -P "$pid" 2>/dev/null | tr '\n' ' ' || true)"
    kill -KILL "$pid" 2>/dev/null || true
    APP_PID=""
    for i in $(seq 1 30); do pid_alive "$pid" || break; sleep 0.05; done
    wait "$pid" 2>/dev/null || true
}
cleanup_crash_children() {
    if [ -n "${CRASH_KIDS:-}" ]; then
        kill -TERM $CRASH_KIDS 2>/dev/null || true
        sleep 0.45
        kill -KILL $CRASH_KIDS 2>/dev/null || true
        CRASH_KIDS=""
    fi
}

run_cli() { # <args...>，CLI_PORT 可覆盖端口
    local port="${CLI_PORT:-$PORT}"
    # 防误拉起生产 App：ControlClient 在端口不可达时会 open -b com.clamawake.app；
    # 非 quit 命令先确认测试端口可达（quit 命令本身不会拉起 App）。
    if [ "${1:-}" != "quit" ] && [ -z "$(probe_send "$port" status)" ]; then
        CLI_OUT="[e2e] 测试端口不可达，跳过 CLI（避免 ControlClient 回退拉起生产 App）"
        CLI_RC=99
        return 0
    fi
    set +e
    CLI_OUT="$(CLAMAWAKE_TEST_PORT="$port" "$APPBIN" "$@" 2>&1)"
    CLI_RC=$?
    set -e
}

expect_preview() { # <label> <prompt needle...>
    local label="$1"; shift
    assert_eq "$CLI_RC" "5" "${label}：首拍 exit 5"
    assert_contains "$CLI_OUT" "needs_user_auth=yes" "${label}：首拍输出 needs_user_auth=yes"
    local needle
    for needle in "$@"; do assert_contains "$CLI_OUT" "$needle" "${label}：prompt 含「${needle}」"; done
}

# ---------- 测试 host（gui/$UID LaunchAgent，不碰 system 域） ----------

bootout_host() {
    /bin/launchctl bootout "gui/$UID_NUM/$LABEL" >/dev/null 2>&1 || true
    local i
    for i in $(seq 1 50); do
        if ! /bin/launchctl print "gui/$UID_NUM/$LABEL" >/dev/null 2>&1 && ! pgrep -x ClamAwakeGateTestHost >/dev/null 2>&1; then
            return 0
        fi
        sleep 0.1
    done
    pkill -TERM -x ClamAwakeGateTestHost 2>/dev/null || true
    sleep 0.3
    pkill -KILL -x ClamAwakeGateTestHost 2>/dev/null || true
    return 0
}

start_host() { # [extra args...]
    local extra=("$@") a before cnt i
    bootout_host
    before="$(grep -c 'self-check ok' "$GATE_LOG" 2>/dev/null || true)"
    before="${before:-0}"
    {
        echo '<?xml version="1.0" encoding="UTF-8"?>'
        echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
        echo '<plist version="1.0"><dict>'
        echo "<key>Label</key><string>$LABEL</string>"
        echo '<key>ProgramArguments</key><array>'
        printf '<string>%s</string>\n' "$HOST" --service-name "$SVC" --pin "$PIN" --state-dir "$STATE_DIR" --gate-file "$GATE_FILE" --log "$GATE_LOG" --idle-seconds 600
        for a in "${extra[@]:-}"; do [ -n "$a" ] && printf '<string>%s</string>\n' "$a"; done
        echo '</array>'
        echo "<key>MachServices</key><dict><key>$SVC</key><true/></dict>"
        echo '<key>RunAtLoad</key><true/>'
        echo '<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>'
        echo '<key>ThrottleInterval</key><integer>1</integer>'
        echo "<key>StandardOutPath</key><string>$HOST_OUT</string>"
        echo "<key>StandardErrorPath</key><string>$HOST_ERR</string>"
        echo '</dict></plist>'
    } > "$HOST_PLIST"
    /bin/launchctl bootstrap "gui/$UID_NUM" "$HOST_PLIST" >/dev/null 2>&1 || {
        echo "  HOST bootstrap 失败:"; cat "$HOST_PLIST"; return 1
    }
    for i in $(seq 1 100); do
        cnt="$(grep -c 'self-check ok' "$GATE_LOG" 2>/dev/null || true)"
        cnt="${cnt:-0}"
        if [ "$cnt" -gt "$before" ]; then sleep 0.25; return 0; fi
        if ! /bin/launchctl print "gui/$UID_NUM/$LABEL" >/dev/null 2>&1; then break; fi
        sleep 0.1
    done
    echo "  HOST 未就绪；gate.log 尾部:"; tail -20 "$GATE_LOG" 2>/dev/null || true
    echo "  host.err:"; tail -20 "$HOST_ERR" 2>/dev/null || true
    return 1
}

reset_service_world() {
    force_cleanup_app
    cleanup_crash_children
    reset_app_env
    CLI_PORT=""
    bootout_host
    write_state false false
    set_gate 0
    defaults delete "$DOMAIN" >/dev/null 2>&1 || true
    defaults delete "$OTHER_BUNDLE_ID" >/dev/null 2>&1 || true
    start_host
    sleep 0.2
}

# ---------- 装置搭建 ----------

echo
echo "== 搭建隔离测试装置（tmp=${TMP}）=="
ditto "$SRC_APP" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - --options runtime "$APP" >/dev/null 2>&1
codesign --verify --deep --strict --all-architectures "$APP"
APP_CD="$(cdhash_of "$APP")"
[ -n "$APP_CD" ] || { echo "ABORT: 解析不到测试 App CDHash"; exit 1; }

ditto "$SRC_APP" "$OTHER_APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $OTHER_BUNDLE_ID" "$OTHER_APP/Contents/Info.plist" >/dev/null
codesign --force --sign - --options runtime "$OTHER_APP" >/dev/null 2>&1
codesign --verify --deep --strict --all-architectures "$OTHER_APP"
OTHER_CD="$(cdhash_of "$OTHER_APP")"
[ -n "$OTHER_CD" ] || { echo "ABORT: 解析不到另一测试 App CDHash"; exit 1; }

cp "$SRC_HOST" "$HOST"
chmod 755 "$HOST"
codesign --force --sign - --options runtime --identifier com.clamawake.gate "$HOST" >/dev/null 2>&1
HOST_CD="$(cdhash_of "$HOST")"
[ -n "$HOST_CD" ] || { echo "ABORT: 解析不到测试 host CDHash"; exit 1; }

write_pin "$PIN" "$BUNDLE_ID" "$APP_CD" "$HOST_CD" com.clamawake.gate 1
write_state false false
set_gate 0
cp "$HERE/GateTestSupport/fake-engine.sh" "$FAKE_ENGINE"
chmod 755 "$FAKE_ENGINE"

swiftc -O "$SRC_PROBE" -o "$PROBE_BIN" 2>"$TMP/logs/probe-build.err" || { echo "ABORT: probe 编译失败"; cat "$TMP/logs/probe-build.err"; exit 1; }
swiftc -O "$SRC_XPC_PROBE" -o "$XPC_PROBE" 2>"$TMP/logs/xpc-probe-build.err" || { echo "ABORT: gate-xpc-probe 编译失败"; cat "$TMP/logs/xpc-probe-build.err"; exit 1; }
cp "$XPC_PROBE" "$XPC_WRONG_ID"
codesign --force --sign - --options runtime --identifier com.clamawake.gate "$XPC_WRONG_ID" >/dev/null 2>&1
cp "$XPC_PROBE" "$XPC_WRONG_CDHASH"
codesign --force --sign - --options runtime --identifier "$BUNDLE_ID" "$XPC_WRONG_CDHASH" >/dev/null 2>&1
cp "$XPC_PROBE" "$XPC_UNSIGNED"
codesign --remove-signature "$XPC_UNSIGNED" >/dev/null 2>&1 || true

echo "  bundle=$BUNDLE_ID port=$PORT service=$SVC"
echo "  测试 App(已重签) CDHash=$APP_CD"
echo "  另一 App(不同 CDHash) CDHash=$OTHER_CD"
echo "  测试 host CDHash=$HOST_CD"
echo "  未钉 probe CDHash(wrong-id)=$(cdhash_of "$XPC_WRONG_ID" || true) / (wrong-cdhash)=$(cdhash_of "$XPC_WRONG_CDHASH" || true)"

# ================= 场景 1–9 =================

section "场景 1：就绪与探测（status 新字段 + 初始 desired=false）"
reset_service_world
launch_app s01
mark_gate
APP_CODE_ID="$(codesign -dv --verbose=4 "$APP" 2>&1 | sed -n 's/^Identifier=//p' | head -n 1)"
OTHER_CODE_ID="$(codesign -dv --verbose=4 "$OTHER_APP" 2>&1 | sed -n 's/^Identifier=//p' | head -n 1)"
PROD_CODE_ID="$(codesign -dv --verbose=4 /Applications/ClamAwake.app 2>&1 | sed -n 's/^Identifier=//p' | head -n 1)"
assert_eq "$APP_CODE_ID" "$BUNDLE_ID" "C-1 门禁正例：测试 App codesign identifier == bundle id"
assert_eq "$OTHER_CODE_ID" "$OTHER_BUNDLE_ID" "C-1 门禁正例：另一测试 App codesign identifier == 其 bundle id"
assert_eq "$PROD_CODE_ID" "com.clamawake.app" "C-1：生产 App codesign identifier=com.clamawake.app（静态只读）"
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "初始 phase=stopped"
assert_contains "$STATUS" "protecting=no" "初始 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "初始假闸 off"
assert_match "$STATUS" "^display_id=$" "旧字段 display_id= 仍在"
assert_match "$STATUS" "^login=" "旧字段 login 仍在"
assert_match "$STATUS" "^power=" "旧字段 power 仍在"
assert_match "$STATUS" "^battery_stop=" "旧字段 battery_stop 仍在"
assert_match "$STATUS" "^thermal_stop=" "旧字段 thermal_stop 仍在"
assert_match "$STATUS" "^countdown=" "旧字段 countdown 仍在"
assert_match "$STATUS" "^last_auto_stop=$" "旧字段 last_auto_stop= 仍在"
assert_contains "$STATUS" "gate_service=ready" "gate_service=ready"
assert_contains "$STATUS" "gate_lease=none" "gate_lease=none"
assert_match "$STATUS" "^gate_pending=$" "gate_pending 空"
assert_match "$STATUS" "^gate_last_result=$" "gate_last_result 空"
assert_contains "$STATUS" "gate_desired=no" "gate_desired=no（初始 state.desired=false）"
expect_gate 0 "初始假闸=0"
expect_state gate_owned false "state.gate_owned=false"
expect_state desired false "state.desired=false"
expect_shell_contains "gate-service state=ready" "shell.log gate-service state=ready"
expect_shell_contains "gate-desired value=false" "shell.log gate-desired value=false"
assert_file_contains "$GATE_LOG" "self-check ok" "gate.log self-check ok"
assert_file_contains "$GATE_LOG" "client-accepted" "gate.log client-accepted（真实连接）"
force_cleanup_app

section "场景 2：CLI 两拍 + 确认窗允许（开启）"
reset_service_world
launch_app s02
send "mode plugged" >/dev/null
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "mode plugged 直接生效（无需两拍）"
run_cli start --wait
assert_eq "$CLI_RC" "0" "插电档 start --wait exit 0（不进两拍）"
assert_not_contains "$CLI_OUT" "needs_user_auth" "插电档 start 不出预告"
assert_contains "$CLI_OUT" "protecting=yes" "插电档 start 后 protecting=yes"
assert_contains "$CLI_OUT" "mode=plugged" "输出 mode=plugged"
if wait_status '^phase=running' 15; then ok "进入 phase=running"; else fail "进入 phase=running 超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=off" "插电档不写闸 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "插电档不持租约 gate_lease=none"
assert_match "$STATUS" "^gate_pending=$" "gate_pending 空"
expect_gate 0 "插电保活不写假闸"
expect_resume_key true "插电运行后本地 resume 键=true（保活意图）"
expect_shell_not_contains "gate-confirm" "插电档 start 无确认窗日志"
run_cli stop
assert_eq "$CLI_RC" "0" "插电档 stop exit 0（无闸可撤不进两拍）"
assert_not_contains "$CLI_OUT" "needs_user_auth" "插电档 stop 不出预告"
assert_contains "$CLI_OUT" "protecting=no" "插电档 stop 后 protecting=no"
if wait_status '^phase=stopped' 10; then ok "插电档 stop 后 phase=stopped"; else fail "插电档 stop 后 phase=stopped 超时"; fi
expect_resume_key false "stop 后本地 resume 键清"
send "mode battery" >/dev/null
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "未保护时 mode battery 直接生效"
assert_contains "$STATUS" "protecting=no" "mode battery 未保护不自动开启"

run_cli start
expect_preview "场景2 start" "确认窗" "无需输入管理员密码" "即将弹出确认窗"
assert_contains "$CLI_OUT" "开启合盖不睡眠" "prompt 说明开启合盖不睡眠"
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "首拍不启动引擎"
assert_contains "$STATUS" "protecting=no" "首拍不保护"
expect_gate 0 "首拍不改假闸"
expect_shell_not_contains "gate-confirm" "首拍不弹确认窗"
run_cli start
assert_eq "$CLI_RC" "0" "start 第二拍 exit 0"
if wait_status '^gate_lease=held' 15; then ok "第二拍后 gate_lease=held"; else fail "gate_lease=held 超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_pending=$' 15; then ok "确认落定后 gate_pending 空"; else fail "gate_pending 清空超时"; fi
wait_status '^gate_last_result=applied' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^phase=running' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "允许后 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "允许后 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "允许后 gate_lease=held"
assert_contains "$STATUS" "gate_last_result=applied" "允许后 gate_last_result=applied"
assert_contains "$STATUS" "gate_desired=yes" "允许后 gate_desired=yes"
assert_match "$STATUS" "^gate_pending=$" "允许后 gate_pending 空"
assert_contains "$STATUS" "phase=running" "允许后 phase=running"
expect_gate 1 "允许后假闸文件=1"
expect_state desired true "允许后 state.desired=true"
expect_state gate_owned true "允许后 state.gate_owned=true"
expect_resume_key true "开启成功后本地 resume 键=true"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then ok "集成测试使用假引擎 stub（不建虚拟屏）"; else fail "假引擎 stub 进程未运行"; fi
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "不得启动真实 vd-engine（虚拟屏风险）"; else ok "未启动真实 vd-engine（无虚拟屏/无 --mirror-main）"; fi
expect_shell_contains "gate-confirm action=hold source=start result=allowed" "shell.log gate-confirm hold allowed"
expect_shell_contains "gate-write path=service action=hold source=cli result=applied" "shell.log gate-write path=service hold applied"
expect_gate_since_contains "hold pid=" "gate.log 记录真实 hold"
force_cleanup_app

section "场景 3：取消 / 超时回滚（开启）"
reset_service_world
APP_CONFIRM="cancel"
launch_app s03-cancel
run_cli start
expect_preview "场景3 取消 start" "确认窗" "无需输入管理员密码"
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "取消场景首拍不启动"
expect_gate 0 "取消场景首拍不改闸"
mark_gate
run_cli start
assert_eq "$CLI_RC" "0" "取消场景第二拍立即返回 exit 0"
if wait_status '^gate_last_result=cancelled' 15; then ok "取消后 gate_last_result=cancelled"; else fail "取消终态超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^phase=stopped' 10 || true
sleep 0.4
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "取消后开启回滚 phase=stopped"
assert_contains "$STATUS" "protecting=no" "取消后 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "取消后 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "取消后 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=cancelled" "取消后状态含 gate_last_result=cancelled"
assert_match "$STATUS" "^gate_pending=$" "取消后 gate_pending 空"
expect_gate 0 "取消后假闸仍为 0"
expect_state desired false "取消回滚后 state.desired=false"
expect_state gate_owned false "取消回滚后 state.gate_owned=false"
expect_resume_key false "取消回滚后本地 resume 键=false"
expect_shell_contains "gate-confirm action=hold source=start result=cancelled" "shell.log gate-confirm hold cancelled"
expect_shell_contains "gate-write path=service action=hold source=cli result=cancelled" "shell.log gate-write hold cancelled"
expect_gate_since_not_contains "hold pid=" "取消路径未向 daemon 发 hold"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "取消回滚后不应有引擎进程"; else ok "取消回滚后无引擎进程"; fi

force_cleanup_app
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
APP_CONFIRM="timeout"
launch_app s03-timeout
run_cli start
expect_preview "场景3 超时 start" "确认窗" "无需输入管理员密码"
run_cli start
assert_eq "$CLI_RC" "0" "超时场景第二拍 exit 0"
if wait_status '^gate_last_result=timeout' 15; then ok "超时后 gate_last_result=timeout"; else fail "超时终态超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^phase=stopped' 10 || true
sleep 0.4
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "超时回滚 phase=stopped"
assert_contains "$STATUS" "protecting=no" "超时回滚 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "超时回滚 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "超时回滚 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=timeout" "超时状态含 gate_last_result=timeout"
expect_gate 0 "超时回滚假闸=0"
expect_state desired false "超时回滚 desired=false"
expect_resume_key false "超时回滚 resume 键=false"
expect_shell_contains "gate-confirm action=hold source=start result=timeout" "shell.log gate-confirm hold timeout"
expect_gate_since_not_contains "hold pid=" "超时路径未向 daemon 发 hold"
force_cleanup_app

section "场景 4：关闭两拍（允许撤闸 / 取消保持）"
reset_service_world
launch_app s04-allow
run_cli start
expect_preview "场景4 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "准备状态假闸=1"
expect_state desired true "准备状态 desired=true"
run_cli stop
expect_preview "场景4 stop" "确认窗" "关闭保活并恢复系统默认睡眠"
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "stop 首拍保持保护"
assert_contains "$STATUS" "sleep_guard=on" "stop 首拍保持闸 on"
run_cli stop
assert_eq "$CLI_RC" "0" "stop 第二拍 exit 0"
if wait_status '^gate_last_result=applied' 15; then ok "stop 允许后 gate_last_result=applied"; else fail "stop 允许终态超时"; fi
wait_status '^phase=stopped' 15 || true
wait_status '^gate_lease=none' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "允许 stop 后 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "允许 stop 后 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "允许 stop 后 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=applied" "允许 stop 后 gate_last_result=applied"
assert_match "$STATUS" "^gate_pending=$" "允许 stop 后 gate_pending 空"
expect_gate 0 "允许 stop 后假闸=0"
expect_state desired false "允许 stop 后 state.desired=false"
expect_state gate_owned false "允许 stop 后 state.gate_owned=false"
expect_resume_key false "允许 stop 后本地 resume 键=false"
expect_shell_contains "gate-confirm action=release source=stop result=allowed" "shell.log gate-confirm release stop allowed"
expect_shell_contains "gate-write path=service action=release source=cli result=applied" "shell.log gate-write release cli applied"

force_cleanup_app
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
launch_app s04-seed
run_cli start
expect_preview "场景4 取消准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "取消准备假闸=1"
expect_state desired true "取消准备 desired=true"
kill_app_9
wait_gate_value 0 3 || true
expect_state desired true "App 被杀后 desired 保留 true"
cleanup_crash_children
reset_app_env
APP_CONFIRM="cancel"
launch_app s04-cancel
if wait_status '^gate_lease=held' 15; then ok "取消模式启动经 desired=true 自动恢复租约"; else fail "取消模式自动恢复租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_desired=yes' 15; then ok "自动恢复后 gate_desired=yes"; else fail "gate_desired=yes 超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "取消模式自动恢复 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "取消模式自动恢复 sleep_guard=on"
expect_gate 1 "取消模式自动恢复假闸=1"
expect_shell_not_contains "gate-confirm" "自动恢复不弹确认窗（无 gate-confirm）"
expect_shell_contains "resume-allowed" "shell.log resume-allowed"
mark_gate
run_cli stop
expect_preview "场景4 stop 取消" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "stop 取消第二拍 exit 0"
if wait_status '^gate_last_result=cancelled' 15; then ok "stop 取消后 gate_last_result=cancelled"; else fail "stop 取消终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "stop 取消后保护保持 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "stop 取消后闸保持 on"
assert_contains "$STATUS" "gate_lease=held" "stop 取消后 gate_lease=held"
assert_contains "$STATUS" "phase=running" "stop 取消后 phase=running"
assert_contains "$STATUS" "gate_last_result=cancelled" "stop 取消状态含 gate_last_result=cancelled"
expect_gate 1 "stop 取消后假闸仍=1"
expect_state desired true "stop 取消后 state.desired 仍 true"
expect_resume_key true "stop 取消后 resume 键仍 true"
expect_shell_contains "gate-confirm action=release source=stop result=cancelled" "shell.log gate-confirm release stop cancelled"
expect_gate_since_not_contains "release pid=" "stop 取消路径未向 daemon 发 release"
force_cleanup_app

section "场景 5：残留态 stop（fake 文件=1 且未保护）"
reset_service_world
set_gate 1
APP_CONFIRM="cancel"
launch_app s05-cancel
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=on" "残留态初始 sleep_guard=on"
assert_contains "$STATUS" "protecting=no" "残留态初始 protecting=no"
assert_contains "$STATUS" "phase=stopped" "残留态初始 phase=stopped"
assert_contains "$STATUS" "gate_lease=none" "残留态初始 gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "残留态初始 gate_desired=no"
run_cli stop
expect_preview "场景5 残留 stop" "确认窗" "关闭保活并恢复系统默认睡眠"
mark_gate
run_cli stop
assert_eq "$CLI_RC" "0" "残留 stop 取消第二拍 exit 0"
if wait_status '^gate_last_result=cancelled' 15; then ok "残留 stop 取消后 gate_last_result=cancelled"; else fail "残留 stop 取消终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=on" "残留 stop 取消后 sleep_guard 仍 on"
assert_contains "$STATUS" "protecting=no" "残留 stop 取消后 protecting=no"
assert_contains "$STATUS" "gate_lease=none" "残留 stop 取消后 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=cancelled" "残留 stop 取消状态含 gate_last_result=cancelled"
expect_gate 1 "残留 stop 取消后假闸仍=1"
expect_state desired false "残留 stop 取消后 desired=false"
expect_shell_contains "gate-confirm action=release source=stop result=cancelled" "残留 stop 取消 gate-confirm 记录"
expect_gate_since_not_contains "release pid=" "残留 stop 取消路径未发 release"

force_cleanup_app
APP_CONFIRM="allow"
launch_app s05-allow
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=on" "残留态 allow 重启后 sleep_guard=on"
assert_contains "$STATUS" "protecting=no" "残留态 allow 重启后 protecting=no"
run_cli stop
expect_preview "场景5 残留 stop allow" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "残留 stop 允许第二拍 exit 0"
if wait_status '^gate_last_result=applied' 15; then ok "残留 stop 允许后 gate_last_result=applied"; else fail "残留 stop 允许终态超时"; fi
if wait_status '^sleep_guard=off' 15; then ok "残留 stop 允许后 sleep_guard=off"; else fail "残留 stop 允许后 sleep_guard 未 off"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "残留 stop 允许后 protecting=no"
assert_contains "$STATUS" "gate_lease=none" "残留 stop 允许后 gate_lease=none"
assert_contains "$STATUS" "phase=stopped" "残留 stop 允许后 phase=stopped"
assert_match "$STATUS" "^gate_pending=$" "残留 stop 允许后 gate_pending 空"
expect_gate 0 "残留 stop 允许后假闸=0"
expect_state desired false "残留 stop 允许后 desired=false"
expect_state gate_owned false "残留 stop 允许后 state.gate_owned=false"
expect_shell_contains "gate-confirm action=release source=stop result=allowed" "残留 stop 允许 gate-confirm 记录"
expect_shell_contains "gate-write path=service action=release source=cli result=applied" "残留 stop 允许 gate-write release applied"
expect_gate_since_contains "release-sweep" "残留 stop 允许路径向 daemon 发 release-sweep（无租约 ensure-off）"
force_cleanup_app

section "场景 6：mode 两拍（plugged/battery × allow/cancel）"
reset_service_world
launch_app s06-allow
run_cli start
expect_preview "场景6 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "准备态 mode=battery"
assert_contains "$STATUS" "protecting=yes" "准备态 protecting=yes"
expect_gate 1 "准备态假闸=1"

run_cli mode plugged
expect_preview "场景6 mode plugged allow" "确认窗" "切换到只在充电时不睡"
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "mode plugged 首拍 mode 不变"
assert_contains "$STATUS" "sleep_guard=on" "mode plugged 首拍闸仍 on"
run_cli mode plugged
assert_eq "$CLI_RC" "0" "mode plugged 允许第二拍 exit 0"
if wait_status '^mode=plugged' 15; then ok "mode plugged 允许后 mode=plugged"; else fail "mode=plugged 超时"; fi
wait_status '^gate_last_result=applied' 15 || true
wait_status '^phase=running' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "mode plugged 允许终态 mode=plugged"
assert_contains "$STATUS" "sleep_guard=off" "mode plugged 允许终态 sleep_guard=off"
assert_contains "$STATUS" "protecting=yes" "mode plugged 允许终态 protecting=yes"
assert_contains "$STATUS" "gate_lease=none" "mode plugged 允许终态 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=applied" "mode plugged 允许终态 gate_last_result=applied"
assert_contains "$STATUS" "gate_desired=no" "mode plugged 允许终态 gate_desired=no"
assert_match "$STATUS" "^gate_pending=$" "mode plugged 允许终态 gate_pending 空"
expect_gate 0 "mode plugged 允许终态假闸=0"
expect_state desired false "mode plugged 允许终态 desired=false"
expect_state gate_owned false "mode plugged 允许终态 state.gate_owned=false"
expect_shell_contains "gate-confirm action=release source=mode plugged result=allowed" "mode plugged allow gate-confirm"
expect_shell_contains "gate-write path=service action=release source=cli result=applied" "mode plugged allow gate-write release"

run_cli mode battery
expect_preview "场景6 mode battery allow" "确认窗" "无需输入管理员密码"
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "mode battery 首拍 mode 仍 plugged"
assert_contains "$STATUS" "sleep_guard=off" "mode battery 首拍闸仍 off"
run_cli mode battery
assert_eq "$CLI_RC" "0" "mode battery 允许第二拍 exit 0"
if wait_status '^mode=battery' 15; then ok "mode battery 允许后 mode=battery"; else fail "mode=battery 超时"; fi
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "mode battery 允许终态 mode=battery"
assert_contains "$STATUS" "sleep_guard=on" "mode battery 允许终态 sleep_guard=on"
assert_contains "$STATUS" "protecting=yes" "mode battery 允许终态 protecting=yes"
assert_contains "$STATUS" "gate_lease=held" "mode battery 允许终态 gate_lease=held"
assert_contains "$STATUS" "gate_last_result=applied" "mode battery 允许终态 gate_last_result=applied"
assert_contains "$STATUS" "gate_desired=yes" "mode battery 允许终态 gate_desired=yes"
expect_gate 1 "mode battery 允许终态假闸=1"
expect_state desired true "mode battery 允许终态 desired=true"
expect_shell_contains "gate-confirm action=hold source=mode battery result=allowed" "mode battery allow gate-confirm"
expect_shell_contains "gate-write path=service action=hold source=cli result=applied" "mode battery allow gate-write hold"

kill_app_9
wait_gate_value 0 3 || true
cleanup_crash_children
reset_app_env
APP_CONFIRM="cancel"
launch_app s06-cancel
if wait_status '^gate_lease=held' 15; then ok "cancel 模式经 resume 自动持租约"; else fail "cancel 模式 resume 持租约超时"; fi
wait_status '^gate_desired=yes' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "cancel 模式准备态 mode=battery"
assert_contains "$STATUS" "protecting=yes" "cancel 模式准备态 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "cancel 模式准备态 sleep_guard=on"
expect_gate 1 "cancel 模式准备态假闸=1"
expect_shell_contains "resume-allowed" "cancel 模式准备 shell.log resume-allowed"
expect_shell_not_contains "gate-confirm" "cancel 模式准备无确认窗"
mark_gate
run_cli mode plugged
expect_preview "场景6 mode plugged cancel" "确认窗" "切换到只在充电时不睡"
run_cli mode plugged
assert_eq "$CLI_RC" "0" "mode plugged 取消第二拍 exit 0"
if wait_status '^gate_last_result=cancelled' 15; then ok "mode plugged 取消后 gate_last_result=cancelled"; else fail "mode plugged 取消终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "mode plugged 取消后 mode 仍 battery"
assert_contains "$STATUS" "sleep_guard=on" "mode plugged 取消后 sleep_guard=on"
assert_contains "$STATUS" "protecting=yes" "mode plugged 取消后 protecting=yes"
assert_contains "$STATUS" "gate_lease=held" "mode plugged 取消后 gate_lease=held"
assert_contains "$STATUS" "gate_last_result=cancelled" "mode plugged 取消状态含 gate_last_result=cancelled"
assert_contains "$STATUS" "gate_desired=yes" "mode plugged 取消后 gate_desired=yes"
expect_gate 1 "mode plugged 取消后假闸仍=1"
expect_state desired true "mode plugged 取消后 desired 仍 true"
expect_shell_contains "gate-confirm action=release source=mode plugged result=cancelled" "mode plugged cancel gate-confirm"
expect_gate_since_not_contains "release pid=" "mode plugged 取消路径未发 release"

kill_app_9
wait_gate_value 0 3 || true
cleanup_crash_children
reset_app_env
APP_CONFIRM="allow"
launch_app s06-switch
if wait_status '^gate_lease=held' 15; then ok "切换准备经 resume 自动持租约"; else fail "切换准备 resume 持租约超时"; fi
run_cli mode plugged
expect_preview "场景6 切换 mode plugged" "确认窗" "切换到只在充电时不睡"
run_cli mode plugged
wait_status '^mode=plugged' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "切换准备 mode=plugged"
assert_contains "$STATUS" "protecting=yes" "切换准备 plugged 仍保护"
assert_contains "$STATUS" "sleep_guard=off" "切换准备 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "切换准备 gate_lease=none"
expect_gate 0 "切换准备假闸=0"

kill_app_9
cleanup_crash_children
reset_app_env
APP_CONFIRM="cancel"
launch_app s06-cancel-plugged
if wait_status '^protecting=yes' 15; then ok "plugged 档按本地键恢复保活"; else fail "plugged 档恢复保活超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
sleep 0.6
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "cancel plugged 准备 mode=plugged"
assert_contains "$STATUS" "protecting=yes" "cancel plugged 准备 protecting=yes"
assert_contains "$STATUS" "sleep_guard=off" "cancel plugged 准备 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "cancel plugged 准备 gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "cancel plugged 准备 gate_desired=no"
expect_gate 0 "cancel plugged 准备假闸=0"
expect_shell_contains "resume-allowed" "cancel plugged 准备 shell.log resume-allowed"
expect_shell_not_contains "gate-confirm" "cancel plugged 准备无确认窗"
mark_gate
run_cli mode battery
expect_preview "场景6 mode battery cancel" "确认窗" "无需输入管理员密码"
run_cli mode battery
assert_eq "$CLI_RC" "0" "mode battery 取消第二拍 exit 0"
if wait_status '^gate_last_result=cancelled' 15; then ok "mode battery 取消后 gate_last_result=cancelled"; else fail "mode battery 取消终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "mode battery 取消后 mode 仍 plugged"
assert_contains "$STATUS" "sleep_guard=off" "mode battery 取消后 sleep_guard 仍 off"
assert_contains "$STATUS" "protecting=yes" "mode battery 取消后 protecting=yes"
assert_contains "$STATUS" "gate_lease=none" "mode battery 取消后 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=cancelled" "mode battery 取消状态含 gate_last_result=cancelled"
assert_contains "$STATUS" "gate_desired=no" "mode battery 取消后 gate_desired=no"
expect_gate 0 "mode battery 取消后假闸仍=0"
expect_state desired false "mode battery 取消后 desired 仍 false"
expect_shell_contains "gate-confirm action=hold source=mode battery result=cancelled" "mode battery cancel gate-confirm"
expect_gate_since_not_contains "hold pid=" "mode battery 取消路径未发 hold"
force_cleanup_app

section "场景 7：quit 两拍（取消不退出 / 允许退出 / 无闸直接 bye）"
reset_service_world
launch_app s07-allow
run_cli start
expect_preview "场景7 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_last_result=applied' 15 || true
kill_app_9
wait_gate_value 0 3 || true
cleanup_crash_children
reset_app_env
APP_CONFIRM="cancel"
launch_app s07-cancel
if wait_status '^gate_lease=held' 15; then ok "quit 取消准备经 resume 持租约"; else fail "quit 取消准备持租约超时"; fi
wait_status '^gate_desired=yes' 15 || true
mark_gate
run_cli quit
expect_preview "场景7 quit 取消" "确认窗" "退出 ClamAwake"
run_cli quit
assert_eq "$CLI_RC" "0" "quit 取消第二拍 exit 0"
if wait_status '^gate_last_result=cancelled' 15; then ok "quit 取消后 gate_last_result=cancelled"; else fail "quit 取消终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "quit 取消后 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "quit 取消后 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "quit 取消后 gate_lease=held"
assert_contains "$STATUS" "phase=running" "quit 取消后 phase=running"
expect_gate 1 "quit 取消后假闸仍=1"
expect_state desired true "quit 取消后 desired 仍 true"
if pid_alive "$APP_PID"; then ok "quit 取消后 App 仍存活"; else fail "quit 取消后 App 不应退出"; fi
expect_shell_contains "gate-confirm action=release source=quit result=cancelled" "quit 取消 gate-confirm 记录"
expect_gate_since_not_contains "release pid=" "quit 取消路径未发 release"

kill_app_9
wait_gate_value 0 3 || true
cleanup_crash_children
reset_app_env
APP_CONFIRM="allow"
launch_app s07-quit-allow
if wait_status '^gate_lease=held' 15; then ok "quit 允许准备经 resume 持租约"; else fail "quit 允许准备持租约超时"; fi
wait_status '^gate_desired=yes' 15 || true
mark_gate
run_cli quit
expect_preview "场景7 quit 允许" "确认窗" "退出 ClamAwake"
QUIT_PID="$APP_PID"
run_cli quit
if [ "$CLI_RC" = "0" ] || [ "$CLI_RC" = "3" ]; then ok "quit 允许第二拍返回（exit ${CLI_RC}）"; else fail "quit 允许第二拍异常 exit ${CLI_RC}（${CLI_OUT}）"; fi
if wait_pid_gone "$QUIT_PID" 8; then ok "quit 允许后 App 进程退出"; else fail "quit 允许后 App 进程未退出"; fi
wait "$QUIT_PID" 2>/dev/null || true
APP_PID=""
wait_gate_value 0 3 || true
expect_gate 0 "quit 允许后假闸=0"
expect_state desired false "quit 允许后 state.desired=false"
expect_state gate_owned false "quit 允许后 state.gate_owned=false"
expect_shell_contains "gate-confirm action=release source=quit result=allowed" "quit 允许 gate-confirm 记录"
expect_shell_contains "gate-write path=service action=release source=cli result=applied" "quit 允许 gate-write release applied"
expect_gate_since_contains "release pid=" "gate.log 记录 release"
expect_gate_since_contains "desired=false" "gate.log release 记录 desired=false"
sleep 0.5
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "quit 后不应有引擎进程"; else ok "quit 后无引擎进程"; fi

force_cleanup_app
cleanup_crash_children
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
APP_CONFIRM="cancel"
launch_app s07-nogate
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "无闸 quit 准备 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "无闸 quit 准备 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "无闸 quit 准备 gate_lease=none"
NOGATE_PID="$APP_PID"
run_cli quit
assert_eq "$CLI_RC" "0" "无闸 quit 直接 exit 0"
assert_contains "$CLI_OUT" "bye" "无闸 quit 输出 bye"
assert_not_contains "$CLI_OUT" "needs_user_auth" "无闸 quit 不出预告"
if wait_pid_gone "$NOGATE_PID" 8; then ok "无闸 quit 后 App 退出"; else fail "无闸 quit 后 App 未退出"; fi
wait "$NOGATE_PID" 2>/dev/null || true
APP_PID=""
expect_gate 0 "无闸 quit 后假闸=0"
expect_state desired false "无闸 quit 后 desired=false"
expect_shell_not_contains "gate-confirm" "无闸 quit 不弹确认窗"
force_cleanup_app

section "场景 8：启动自动恢复（须 root desired=true；不弹确认窗）"
reset_service_world
launch_app s08
run_cli start
expect_preview "场景8 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "准备态假闸=1"
expect_state desired true "准备态 desired=true"
expect_state gate_owned true "准备态 gate_owned=true"
expect_resume_key true "准备态本地 resume 键=true"
kill_app_9
if wait_gate_value 0 3; then ok "App 被杀后假闸 0（断连释放）"; else fail "App 被杀后假闸未在 3s 内归 0"; fi
expect_state desired true "App 被杀后 desired 保留 true"
cleanup_crash_children
mark_gate
reset_app_env
APP_CONFIRM="cancel"
launch_app s08-resume
if wait_status '^gate_lease=held' 15; then ok "重启后自动恢复 gate_lease=held"; else fail "重启自动恢复租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_desired=yes' 15 || true
wait_status '^protecting=yes' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "phase=running" "自动恢复 phase=running"
assert_contains "$STATUS" "protecting=yes" "自动恢复 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "自动恢复 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "自动恢复 gate_lease=held"
assert_contains "$STATUS" "gate_desired=yes" "自动恢复 gate_desired=yes"
assert_match "$STATUS" "^gate_pending=$" "自动恢复 gate_pending 空"
expect_gate 1 "自动恢复假闸=1"
expect_state desired true "自动恢复 state.desired=true"
expect_shell_contains "resume-allowed" "自动恢复 shell.log resume-allowed"
expect_shell_contains "gate-write path=service action=hold source=resume result=applied" "自动恢复 gate-write source=resume applied"
expect_shell_not_contains "gate-confirm" "自动恢复不弹确认窗（无 gate-confirm）"
expect_gate_since_contains "hold pid=" "gate.log 记录恢复 hold"
expect_gate_since_contains "reason=resume" "gate.log hold reason=resume"
force_cleanup_app

section "场景 9：自动停止自动撤闸（服务模式，无确认窗）"
reset_service_world
reset_app_env
APP_CONFIRM="allow"
APP_BATTERY=25
APP_ON_BATTERY=1
launch_app s09
run_cli start
expect_preview "场景9 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
if wait_status '^gate_lease=held' 15; then ok "自动停止准备 gate_lease=held"; else fail "自动停止准备持租约超时"; fi
wait_status '^gate_last_result=applied' 15 || true
wait_status '^phase=running' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "自动停止准备 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "自动停止准备 sleep_guard=on"
assert_contains "$STATUS" "gate_desired=yes" "自动停止准备 gate_desired=yes"
expect_gate 1 "自动停止准备假闸=1"
expect_state desired true "自动停止准备 desired=true"
SHELL_MARK=$(wc -l < "$SHELL_LOG" 2>/dev/null | tr -d ' ' || true)
SHELL_MARK="${SHELL_MARK:-0}"
mark_gate
send "battery-stop 30" >/dev/null
if wait_status '^protecting=no' 10; then ok "自动停止触发 protecting=no"; else fail "自动停止未触发（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_last_result=applied' 15; then ok "自动停止后 gate_last_result=applied"; else fail "自动停止终态超时"; fi
wait_status '^phase=stopped' 10 || true
sleep 0.5
STATUS="$(send status)"
assert_contains "$STATUS" "last_auto_stop=battery" "last_auto_stop=battery"
assert_contains "$STATUS" "protecting=no" "自动停止后 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "自动停止后 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "自动停止后 gate_lease=none"
assert_contains "$STATUS" "phase=stopped" "自动停止后 phase=stopped"
assert_contains "$STATUS" "gate_desired=no" "自动停止后 gate_desired=no"
assert_match "$STATUS" "^gate_pending=$" "自动停止后 gate_pending 空"
expect_gate 0 "自动停止后假闸=0"
expect_state desired false "自动停止后 desired=false"
expect_state gate_owned false "自动停止后 state.gate_owned=false"
expect_resume_key false "自动停止后本地 resume 键=false"
expect_shell_contains "auto-stop reason=battery battery_percent=25 threshold=30" "shell.log auto-stop battery 事件"
expect_shell_contains "gate-write path=service action=release source=auto result=applied" "shell.log 自动释放 source=auto applied"
NEW_SHELL="$(tail -n +$((SHELL_MARK + 1)) "$SHELL_LOG" 2>/dev/null || true)"
assert_not_contains "$NEW_SHELL" "gate-confirm" "自动停止不弹确认窗（触发后无新增 gate-confirm）"
expect_gate_since_contains "release pid=" "gate.log 记录自动释放 release"
expect_gate_since_contains "desired=false" "gate.log 自动释放 desired=false"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "自动停止后引擎仍在"; else ok "自动停止后引擎已退出"; fi
force_cleanup_app

# ================= 场景 10–14 =================

section "场景 10：App 崩溃/被杀自动撤闸 + desired 保留 + 重启自动恢复"
reset_service_world
launch_app s10
run_cli start
expect_preview "场景10 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "准备态假闸=1"
expect_state desired true "准备态 desired=true"
expect_resume_key true "准备态本地 resume 键=true"
mark_gate
T0="$(now_sec)"
kill_app_9
if wait_gate_value 0 3; then
    T1="$(now_sec)"
    ELAPSED="$(awk -v a="$T0" -v b="$T1" 'BEGIN { printf "%.2f", b - a }')"
    if awk -v e="$ELAPSED" 'BEGIN { exit !(e <= 2.0) }'; then
        ok "App 被杀后 ≤2s 假闸归 0（实测 ${ELAPSED}s）"
    else
        fail "App 被杀后撤闸超过 2s（实测 ${ELAPSED}s）"
    fi
else
    fail "App 被杀后假闸未在 3s 内归 0（当前 $(gate_value)）"
fi
expect_state desired true "App 被杀后 state.desired 保留 true"
expect_state gate_owned false "App 被杀后 state.gate_owned=false"
expect_gate_since_contains "disconnect-release" "gate.log 记录 disconnect-release"
expect_gate_since_contains "desired=kept" "gate.log disconnect 保留 desired"
cleanup_crash_children
mark_gate
reset_app_env
APP_CONFIRM="cancel"
launch_app s10-resume
if wait_status '^gate_lease=held' 15; then ok "重启后自动恢复 gate_lease=held"; else fail "重启自动恢复租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "自动恢复 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "自动恢复 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "自动恢复 gate_lease=held"
assert_contains "$STATUS" "gate_desired=yes" "自动恢复 gate_desired=yes"
expect_gate 1 "自动恢复假闸=1"
expect_state desired true "自动恢复 state.desired=true"
expect_state gate_owned true "自动恢复 state.gate_owned=true"
expect_shell_contains "resume-allowed" "自动恢复 shell.log resume-allowed"
expect_shell_not_contains "gate-confirm" "自动恢复不弹确认窗"
expect_gate_since_contains "hold pid=" "gate.log 恢复 hold"
expect_gate_since_contains "reason=resume" "gate.log 恢复 hold reason=resume"
force_cleanup_app

section "场景 11：daemon 崩溃对账 + App 重连（desired 门）/ 重连失败回滚 / desired=false 重连被拒"
reset_service_world
launch_app s11-allow
run_cli start
expect_preview "场景11 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "11A 准备 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "11A 准备 sleep_guard=on"
expect_gate 1 "11A 准备假闸=1"
expect_state desired true "11A 准备 desired=true"
HOST_PID_BEFORE="$(pgrep -x ClamAwakeGateTestHost | head -n 1 || true)"
mark_gate
kill -KILL "$HOST_PID_BEFORE"
NEW_HOST=""
TRANSIENT_SEEN=0
for i in $(seq 1 50); do
    if [ -z "$NEW_HOST" ]; then
        cand="$(pgrep -x ClamAwakeGateTestHost | head -n 1 || true)"
        if [ -n "$cand" ] && [ "$cand" != "$HOST_PID_BEFORE" ]; then NEW_HOST="$cand"; fi
    fi
    s="$(send status)"
    case "$s" in
        *"gate_pending=apply"*|*"gate_service=unavailable"*) TRANSIENT_SEEN=1 ;;
    esac
    if printf '%s' "$s" | grep -q '^gate_lease=held' && [ -n "$NEW_HOST" ]; then break; fi
    sleep 0.05
done
if [ -n "$NEW_HOST" ]; then ok "launchd 已拉起新 host（pid ${HOST_PID_BEFORE} → ${NEW_HOST}）"; else fail "launchd 未拉起新 host"; fi
if wait_status '^gate_lease=held' 10; then ok "App 重连后 gate_lease=held"; else fail "重连未恢复租约（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_last_result=applied' 10 || true
wait_status '^gate_service=ready' 10 || true
STATUS="$(send status)"
assert_contains "$STATUS" "gate_service=ready" "重连后 gate_service=ready"
assert_contains "$STATUS" "gate_lease=held" "重连后 gate_lease=held"
assert_contains "$STATUS" "protecting=yes" "重连后 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "重连后 sleep_guard=on"
assert_contains "$STATUS" "gate_desired=yes" "重连后 gate_desired=yes"
assert_contains "$STATUS" "phase=running" "重连后 phase=running"
expect_gate 1 "重连后假闸=1"
expect_state desired true "重连后 desired=true"
expect_state gate_owned true "重连后 state.gate_owned=true"
if [ "$TRANSIENT_SEEN" = "1" ]; then ok "重连期间 status 出现 gate_pending=apply / gate_service=unavailable"; else note "采样未捕获短暂状态（恢复很快）；以 gate.log 对账+reconnect hold 为准"; fi
expect_gate_since_contains "reconcile state=owned action=off result=ok desired=kept" "gate.log 重启对账：撤闸且 desired 保留"
expect_gate_since_contains "hold pid=" "gate.log 有重连 hold"
expect_gate_since_contains "reason=reconnect" "gate.log 重连 hold reason=reconnect"
expect_shell_contains "gate-lease-restored" "shell.log gate-lease-restored"

# 11B：bootout host 且不重启 → 重连 5 次失败 → 回滚保活
mark_gate
bootout_host
if wait_status '^gate_last_result=failed' 12; then ok "host 停止后重连失败 gate_last_result=failed"; else fail "重连失败终态超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^protecting=no' 12; then ok "重连失败回滚 protecting=no"; else fail "回滚 protecting=no 超时"; fi
wait_status '^phase=stopped' 8 || true
sleep 0.4
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "重连失败终态 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "重连失败终态 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "重连失败终态 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=failed" "重连失败终态 gate_last_result=failed"
assert_contains "$STATUS" "gate_service=unavailable" "host 停止期间 gate_service=unavailable"
assert_contains "$STATUS" "gate_desired=unknown" "host 停止期间 gate_desired=unknown"
assert_contains "$STATUS" "phase=stopped" "重连失败回滚 phase=stopped"
expect_gate 0 "host SIGTERM 释放闸：假闸=0"
expect_state desired true "host 停止期间 desired 保留旧值 true（尽力 release 不可达，不称已清）"
expect_resume_key false "重连失败回滚清本地 resume 键"
expect_shell_contains "gate-lease-lost action=rollback" "shell.log gate-lease-lost action=rollback"
expect_gate_since_contains "sigterm" "gate.log bootout 触发 sigterm 释放"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "重连失败回滚后引擎仍在"; else ok "重连失败回滚后引擎已退出"; fi
start_host
sleep 0.3
STATUS="$(send status)"
assert_contains "$STATUS" "gate_service=ready" "host 重启后 gate_service=ready"
assert_contains "$STATUS" "gate_desired=yes" "host 重启后 gate_desired=yes（desired 保留）"
assert_contains "$STATUS" "protecting=no" "回滚后 host 重启不自动重新持租约"
assert_contains "$STATUS" "gate_lease=none" "回滚后 host 重启 gate_lease=none"
expect_gate 0 "回滚后 host 重启假闸仍=0"

# 11C：host 停止期间写 state.desired=false → 重启 host，App 重连被拒（不 hold）→ 回滚
force_cleanup_app
bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host
launch_app s11c-allow
run_cli start
expect_preview "场景11C 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "11C 准备假闸=1"
expect_state desired true "11C 准备 desired=true"
mark_gate
bootout_host
write_state false false
start_host
if wait_status '^gate_last_result=failed' 12; then ok "desired=false 时重连被拒 → gate_last_result=failed"; else fail "desired=false 重连被拒终态超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^protecting=no' 12; then ok "desired=false 重连被拒后回滚 protecting=no"; else fail "desired=false 回滚超时"; fi
wait_status '^phase=stopped' 8 || true
sleep 0.4
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "desired=false 重连被拒终态 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "desired=false 重连被拒终态 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "desired=false 重连被拒终态 gate_lease=none"
assert_contains "$STATUS" "gate_last_result=failed" "desired=false 重连被拒终态 gate_last_result=failed"
assert_contains "$STATUS" "gate_desired=no" "desired=false 重连被拒终态 gate_desired=no"
assert_contains "$STATUS" "gate_service=ready" "desired=false 重连被拒终态 gate_service=ready"
expect_gate 0 "desired=false 重连被拒：假闸保持 0"
expect_state desired false "desired=false 重连被拒：state.desired=false"
expect_state gate_owned false "desired=false 重连被拒：state.gate_owned=false"
expect_resume_key false "desired=false 重连被拒：resume 键清"
expect_shell_contains "gate-lease-lost action=rollback" "shell.log 记录重连被拒 rollback"
expect_gate_since_contains "client-accepted" "重启 host 后 App 重连已到达 daemon（现读 desired=false 后被拒）"
expect_gate_since_not_contains "hold pid=" "desired=false 重连被拒：不 hold"
expect_gate_since_not_contains "pmset-write target=1" "desired=false 重连被拒：不写闸 1"
force_cleanup_app

section "场景 12：身份拒绝（未钉客户端被拒；不同 CDHash 的 App → unavailable）"
reset_service_world
mark_gate
run_unpinned_probe() { # <bin> <label>
    local bin="$1" label="$2" out rc
    set +e
    out="$(CLAMAWAKE_TEST_PORT="$PORT" "$bin" --service "$SVC" --op hold --reason "$label" --timeout 2 2>&1)"
    rc=$?
    set -e
    if [ "$rc" != "0" ] || ! printf '%s' "$out" | grep -q 'reply='; then
        ok "${label}：未钉客户端未获回复（exit ${rc}）"
    else
        fail "${label}：未钉客户端竟收到回复（${out}）"
    fi
    if printf '%s' "$out" | grep -q '"ok":true'; then fail "${label}：回复含 ok=true"; fi
}
run_unpinned_probe "$XPC_WRONG_ID" "wrong-id probe"
run_unpinned_probe "$XPC_WRONG_CDHASH" "wrong-cdhash probe"
run_unpinned_probe "$XPC_UNSIGNED" "unsigned probe"
sleep 0.3
expect_gate 0 "未钉 hold 后假闸保持 0"
expect_state desired false "未钉 hold 后 desired=false"
expect_state gate_owned false "未钉 hold 后 gate_owned=false"
expect_gate_since_not_contains "hold pid=" "gate.log 无未钉客户端 hold"
expect_gate_since_not_contains "pmset-write target=1" "gate.log 无未钉客户端写闸"

mkdir -p "$TMP/logs/s12-other"
SHELL_LOG="$TMP/logs/s12-other/shell.log"
launch_process "$PORT_B" "cancel" "$PIN" "$GATE_FILE" "$TMP/logs/s12-other" 100 0 nominal "$OTHER_BIN"
APP_PID_B=$!
wait_app_ready "$PORT_B" "$TMP/logs/s12-other"
STATUS="$(send_b status)"
assert_contains "$STATUS" "gate_service=unavailable" "不同 CDHash 的 App：gate_service=unavailable"
assert_contains "$STATUS" "gate_lease=none" "不同 CDHash 的 App：gate_lease=none"
assert_contains "$STATUS" "gate_desired=unknown" "不同 CDHash 的 App：gate_desired=unknown"
assert_contains "$STATUS" "protecting=no" "不同 CDHash 的 App：protecting=no"
assert_contains "$STATUS" "phase=stopped" "不同 CDHash 的 App：phase=stopped"
expect_gate 0 "不同 CDHash 的 App：假闸保持 0"
expect_state desired false "不同 CDHash 的 App：desired=false"
expect_state gate_owned false "不同 CDHash 的 App：gate_owned=false"
assert_file_contains "$TMP/logs/s12-other/shell.log" "gate-service state=unavailable" "不同 CDHash 的 App shell.log gate-service unavailable"
expect_gate_since_not_contains "hold pid=" "不同 CDHash 的 App 未产生 hold"
force_cleanup_app

section "场景 13：协议不匹配（host protocol=2 → gate_service=mismatch + 回退 fake）"
reset_service_world
bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host "--protocol-version" "2"
APP_CONFIRM="cancel"
launch_app s13
STATUS="$(send status)"
assert_contains "$STATUS" "gate_service=mismatch" "host protocol=2：App gate_service=mismatch"
assert_contains "$STATUS" "gate_desired=unknown" "协议不匹配：gate_desired=unknown"
assert_contains "$STATUS" "gate_lease=none" "协议不匹配：gate_lease=none"
assert_contains "$STATUS" "phase=stopped" "协议不匹配：phase=stopped"
expect_shell_contains "gate-service state=mismatch" "shell.log gate-service state=mismatch"
run_cli start
expect_preview "场景13 start 回退" "管理员授权窗" "输密码以允许合盖不睡眠"
assert_not_contains "$CLI_OUT" "确认窗" "协议不匹配回退 prompt 不是确认窗措辞"
run_cli start
assert_eq "$CLI_RC" "0" "协议不匹配回退 start 第二拍 exit 0"
if wait_status '^protecting=yes' 15; then ok "协议不匹配回退 start 生效 protecting=yes"; else fail "回退 start 超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_last_result=applied' 15; then ok "回退 start gate_last_result=applied"; else fail "回退 start 终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=on" "回退 start 后假闸 on"
assert_contains "$STATUS" "gate_lease=none" "回退 start 不持服务租约"
assert_contains "$STATUS" "gate_desired=unknown" "回退 start gate_desired=unknown"
assert_contains "$STATUS" "phase=running" "回退 start phase=running"
expect_gate 1 "回退 start 写假闸=1"
expect_state desired false "回退路径不写 daemon desired"
expect_shell_contains "gate-write path=osascript action=hold source=cli result=applied" "回退 start shell.log osascript hold applied"
expect_shell_not_contains "gate-confirm" "协议不匹配回退无确认窗"
run_cli stop
expect_preview "场景13 stop 回退" "管理员授权窗" "恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "协议不匹配回退 stop 第二拍 exit 0"
if wait_status '^protecting=no' 15; then ok "回退 stop 生效 protecting=no"; else fail "回退 stop 超时"; fi
if wait_status '^gate_last_result=applied' 15; then ok "回退 stop gate_last_result=applied"; else fail "回退 stop 终态超时"; fi
sleep 0.3
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=off" "回退 stop 后假闸 off"
assert_contains "$STATUS" "gate_lease=none" "回退 stop gate_lease=none"
assert_contains "$STATUS" "phase=stopped" "回退 stop phase=stopped"
expect_gate 0 "回退 stop 假闸=0"
expect_shell_contains "gate-write path=osascript action=release source=cli result=applied" "回退 stop shell.log osascript release applied"
assert_file_contains "$GATE_LOG" "unsupported-protocol" "gate.log 记录 unsupported-protocol"
force_cleanup_app
bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host

section "场景 14：回退路径（无服务 not_installed / 服务不可用 unavailable；fake 执行器）"
reset_app_env
APP_PIN="$NO_PIN"
APP_GATE_FILE=""
APP_CONFIRM="cancel"
launch_app s14-fallback
STATUS="$(send status)"
assert_contains "$STATUS" "gate_service=not_installed" "无 pin：gate_service=not_installed"
assert_contains "$STATUS" "gate_desired=unknown" "无服务：gate_desired=unknown"
assert_contains "$STATUS" "mode=battery" "回退准备 mode=battery"
assert_contains "$STATUS" "sleep_guard=off" "回退准备假闸 off"
run_cli start
expect_preview "场景14 start 回退" "管理员授权窗" "输密码以允许合盖不睡眠"
assert_not_contains "$CLI_OUT" "确认窗" "回退 start prompt 非确认窗措辞"
run_cli start
assert_eq "$CLI_RC" "0" "回退 start 第二拍 exit 0"
if wait_status '^protecting=yes' 15; then ok "无服务回退 start protecting=yes"; else fail "无服务回退 start 超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_last_result=applied' 15; then ok "无服务回退 start gate_last_result=applied"; else fail "回退 start 终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=on" "无服务回退 start sleep_guard=on"
assert_contains "$STATUS" "gate_lease=none" "无服务回退不持租约"
assert_contains "$STATUS" "phase=running" "无服务回退 phase=running"
expect_shell_contains "gate-write path=osascript action=hold source=cli result=applied" "无服务回退 shell.log osascript hold applied"
expect_shell_not_contains "gate-confirm" "无服务回退无确认窗"
run_cli stop
expect_preview "场景14 stop 回退" "管理员授权窗" "恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "回退 stop 第二拍 exit 0"
if wait_status '^protecting=no' 15; then ok "无服务回退 stop protecting=no"; else fail "无服务回退 stop 超时"; fi
if wait_status '^gate_last_result=applied' 15; then ok "无服务回退 stop gate_last_result=applied"; else fail "回退 stop 终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=off" "无服务回退 stop sleep_guard=off"
expect_shell_contains "gate-write path=osascript action=release source=cli result=applied" "无服务回退 shell.log osascript release applied"
run_cli start
expect_preview "场景14 mode 准备 start" "管理员授权窗" "输密码以允许合盖不睡眠"
run_cli start
if wait_status '^protecting=yes' 15; then ok "回退准备 mode 测试保护中"; else fail "回退准备 mode 测试开启超时"; fi
wait_status '^sleep_guard=on' 10 || true
run_cli mode plugged
expect_preview "场景14 mode plugged 回退" "管理员授权窗" "输密码以切换到只在充电时不睡"
run_cli mode plugged
assert_eq "$CLI_RC" "0" "回退 mode plugged 第二拍 exit 0"
if wait_status '^mode=plugged' 15; then ok "回退 mode plugged 生效"; else fail "回退 mode plugged 超时"; fi
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "回退 mode plugged 终态 mode=plugged"
assert_contains "$STATUS" "protecting=yes" "回退 mode plugged 终态 protecting=yes"
assert_contains "$STATUS" "sleep_guard=off" "回退 mode plugged 终态 sleep_guard=off"
expect_shell_contains "gate-write path=osascript action=release source=cli result=applied" "回退 mode plugged shell.log osascript release applied"
run_cli mode battery
expect_preview "场景14 mode battery 回退" "管理员授权窗" "输密码以切换到任何情况都不睡"
run_cli mode battery
assert_eq "$CLI_RC" "0" "回退 mode battery 第二拍 exit 0"
if wait_status '^mode=battery' 15; then ok "回退 mode battery 生效"; else fail "回退 mode battery 超时"; fi
wait_status '^sleep_guard=on' 10 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "回退 mode battery 终态 mode=battery"
assert_contains "$STATUS" "sleep_guard=on" "回退 mode battery 终态 sleep_guard=on"
assert_contains "$STATUS" "protecting=yes" "回退 mode battery 终态 protecting=yes"
expect_shell_contains "gate-write path=osascript action=hold source=cli result=applied" "回退 mode battery shell.log osascript hold applied"
run_cli quit
expect_preview "场景14 quit 回退" "管理员授权窗" "退出 ClamAwake"
FALLBACK_QUIT_PID="$APP_PID"
run_cli quit
assert_eq "$CLI_RC" "0" "回退 quit 第二拍 exit 0"
assert_contains "$CLI_OUT" "bye" "回退 quit 输出 bye"
if wait_pid_gone "$FALLBACK_QUIT_PID" 8; then ok "回退 quit 后 App 退出"; else fail "回退 quit 后 App 未退出"; fi
wait "$FALLBACK_QUIT_PID" 2>/dev/null || true
APP_PID=""
# 回退 quit 走 prepareForTermination → fallback.setEnabled(false)（不经 applyReleaseViaFallback，故无 gate-write 日志行）；
# 断言以「bye + 进程退出 + fake 撤闸（若置 GATE_FILE 可读）」为准，见上。
sleep 0.4
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "回退 quit 后引擎仍在"; else ok "回退 quit 后引擎已退出"; fi

bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
APP_PIN="$PIN"
APP_GATE_FILE=""
APP_CONFIRM="cancel"
launch_app s14-unavailable
STATUS="$(send status)"
assert_contains "$STATUS" "gate_service=unavailable" "有 pin 无服务：gate_service=unavailable"
assert_contains "$STATUS" "gate_desired=unknown" "有 pin 无服务：gate_desired=unknown"
assert_contains "$STATUS" "gate_lease=none" "有 pin 无服务：gate_lease=none"
run_cli start
expect_preview "场景14 unavailable start" "管理员授权窗" "输密码以允许合盖不睡眠"
run_cli start
assert_eq "$CLI_RC" "0" "unavailable 回退 start 第二拍 exit 0"
if wait_status '^protecting=yes' 15; then ok "unavailable 回退 start 生效"; else fail "unavailable 回退 start 超时"; fi
if wait_status '^gate_last_result=applied' 15; then ok "unavailable 回退 start gate_last_result=applied"; else fail "unavailable 回退 start 终态超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=on" "unavailable 回退 start 假闸 on"
assert_contains "$STATUS" "gate_lease=none" "unavailable 回退不持租约"
expect_shell_contains "gate-write path=osascript action=hold source=cli result=applied" "unavailable 回退 shell.log osascript hold applied"
expect_shell_not_contains "gate-confirm" "unavailable 回退无确认窗"
run_cli stop
expect_preview "场景14 unavailable stop" "管理员授权窗" "恢复系统默认睡眠"
run_cli stop
if wait_status '^protecting=no' 15; then ok "unavailable 回退 stop 生效"; else fail "unavailable 回退 stop 超时"; fi
sleep 0.3
STATUS="$(send status)"
assert_contains "$STATUS" "sleep_guard=off" "unavailable 回退 stop 后假闸 off"
expect_shell_contains "gate-write path=osascript action=release source=cli result=applied" "unavailable 回退 stop shell.log osascript release applied"
force_cleanup_app
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host

section "场景 15：预检拒开（服务模式 battery / 回退模式 thermal；不建屏、不预告、清旧标记）"
reset_service_world
reset_app_env
APP_CONFIRM="allow"
APP_BATTERY=25
APP_ON_BATTERY=1
launch_app s15-svc
send "battery-stop 30" >/dev/null
STATUS="$(send status)"
assert_contains "$STATUS" "battery_stop=30" "服务模式预检准备：battery_stop=30"
assert_contains "$STATUS" "power=battery" "服务模式预检准备：power=battery"
defaults write "$DOMAIN" authAnnouncedAt -int "$(date +%s)"
defaults write "$DOMAIN" authAnnouncedAction -string start
mark_gate
SHELL_MARK=$(wc -l < "$SHELL_LOG" 2>/dev/null | tr -d ' ' || true)
SHELL_MARK="${SHELL_MARK:-0}"
run_cli start
assert_eq "$CLI_RC" "0" "服务模式预检拒开 start exit 0（不预告）"
assert_not_contains "$CLI_OUT" "needs_user_auth" "服务模式预检拒开不出授权预告"
assert_contains "$CLI_OUT" "last_auto_stop=battery" "服务模式预检拒开输出 last_auto_stop=battery"
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "服务模式预检拒开 phase=stopped"
assert_contains "$STATUS" "protecting=no" "服务模式预检拒开 protecting=no"
assert_contains "$STATUS" "last_auto_stop=battery" "服务模式预检拒开 last_auto_stop=battery"
assert_match "$STATUS" "^gate_pending=$" "服务模式预检拒开 gate_pending 空"
if defaults read "$DOMAIN" authAnnouncedAt >/dev/null 2>&1; then fail "服务模式预检拒开后旧 authAnnouncedAt 标记应清除"; else ok "服务模式预检拒开后旧 authAnnouncedAt 标记已清除"; fi
if defaults read "$DOMAIN" authAnnouncedAction >/dev/null 2>&1; then fail "服务模式预检拒开后旧 authAnnouncedAction 标记应清除"; else ok "服务模式预检拒开后旧 authAnnouncedAction 标记已清除"; fi
sleep 0.5
expect_gate 0 "服务模式预检拒开不写假闸"
expect_state desired false "服务模式预检拒开 desired=false"
expect_gate_since_not_contains "hold pid=" "服务模式预检拒开无 hold"
expect_shell_contains "start-blocked reason=battery battery_percent=25 threshold=30" "服务模式预检拒开 shell.log start-blocked battery"
NEW_SHELL="$(tail -n +$((SHELL_MARK + 1)) "$SHELL_LOG" 2>/dev/null || true)"
assert_not_contains "$NEW_SHELL" "gate-confirm" "服务模式预检拒开不弹确认窗"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "服务模式预检拒开后不应起引擎"; else ok "服务模式预检拒开后未起引擎（不建屏）"; fi

force_cleanup_app
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
APP_PIN="$NO_PIN"
APP_GATE_FILE=""
APP_CONFIRM="cancel"
APP_THERMAL="serious"
launch_app s15-fb
STATUS="$(send status)"
assert_contains "$STATUS" "gate_service=not_installed" "回退预检准备 gate_service=not_installed"
assert_contains "$STATUS" "thermal_stop=on" "回退预检准备 thermal_stop=on（默认）"
defaults write "$DOMAIN" authAnnouncedAt -int "$(date +%s)"
defaults write "$DOMAIN" authAnnouncedAction -string start
SHELL_MARK=$(wc -l < "$SHELL_LOG" 2>/dev/null | tr -d ' ' || true)
SHELL_MARK="${SHELL_MARK:-0}"
mark_gate
run_cli start
assert_eq "$CLI_RC" "0" "回退模式预检拒开 start exit 0（不预告）"
assert_not_contains "$CLI_OUT" "needs_user_auth" "回退模式预检拒开不出授权预告"
assert_contains "$CLI_OUT" "last_auto_stop=thermal" "回退模式预检拒开输出 last_auto_stop=thermal"
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "回退模式预检拒开 protecting=no"
assert_contains "$STATUS" "last_auto_stop=thermal" "回退模式预检拒开 last_auto_stop=thermal"
assert_contains "$STATUS" "phase=stopped" "回退模式预检拒开 phase=stopped"
if defaults read "$DOMAIN" authAnnouncedAt >/dev/null 2>&1; then fail "回退模式预检拒开后旧 authAnnouncedAt 标记应清除"; else ok "回退模式预检拒开后旧 authAnnouncedAt 标记已清除"; fi
if defaults read "$DOMAIN" authAnnouncedAction >/dev/null 2>&1; then fail "回退模式预检拒开后旧 authAnnouncedAction 标记应清除"; else ok "回退模式预检拒开后旧 authAnnouncedAction 标记已清除"; fi
sleep 0.5
expect_gate 0 "回退模式预检拒开不写假闸"
expect_gate_since_not_contains "hold pid=" "回退模式预检拒开无 hold"
expect_shell_contains "start-blocked reason=thermal thermal=serious" "回退模式预检拒开 shell.log start-blocked thermal"
NEW_SHELL="$(tail -n +$((SHELL_MARK + 1)) "$SHELL_LOG" 2>/dev/null || true)"
assert_not_contains "$NEW_SHELL" "gate-confirm" "回退模式预检拒开不弹确认窗"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "回退模式预检拒开后不应起引擎"; else ok "回退模式预检拒开后未起引擎（不建屏）"; fi
force_cleanup_app
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host

section "场景 16：多连接/多实例幂等（同 CDHash 两实例各持租约，引用计数）"
reset_service_world
launch_app s16-A
run_cli start
expect_preview "场景16 A start" "确认窗" "无需输入管理员密码"
run_cli start
if wait_status '^gate_lease=held' 15; then ok "实例 A gate_lease=held"; else fail "实例 A 持租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "实例 A 持租约后假闸=1"
expect_state desired true "实例 A 持租约后 desired=true"
APP_PID_A="$APP_PID"
defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool false
mkdir -p "$TMP/logs/s16-B"
launch_process "$PORT_B" "allow" "$PIN" "$GATE_FILE" "$TMP/logs/s16-B" 100 0 nominal
APP_PID_B=$!
wait_app_ready "$PORT_B" "$TMP/logs/s16-B"
STATUS_B="$(send_b status)"
assert_contains "$STATUS_B" "phase=stopped" "实例 B 未开启时 phase=stopped"
assert_contains "$STATUS_B" "protecting=no" "实例 B 未开启时 protecting=no"
assert_contains "$STATUS_B" "gate_service=ready" "实例 B gate_service=ready"
assert_contains "$STATUS_B" "gate_lease=none" "实例 B 未持租约 gate_lease=none"
assert_contains "$STATUS_B" "gate_desired=yes" "实例 B 读到 daemon desired=yes"
assert_contains "$STATUS_B" "sleep_guard=on" "实例 B 读到实际闸=on（A 持有）"
mark_gate
CLI_PORT="$PORT_B"
run_cli start
expect_preview "场景16 B start" "确认窗" "无需输入管理员密码"
run_cli start
CLI_PORT=""
assert_eq "$CLI_RC" "0" "实例 B start 第二拍 exit 0"
if wait_status '^gate_lease=held' 15 "$PORT_B"; then ok "实例 B 持租约 gate_lease=held"; else fail "实例 B 持租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_last_result=applied' 15 "$PORT_B" || true
STATUS_B="$(send_b status)"
assert_contains "$STATUS_B" "protecting=yes" "实例 B 开启后 protecting=yes"
assert_contains "$STATUS_B" "gate_lease=held" "实例 B 开启后 gate_lease=held"
assert_contains "$STATUS_B" "gate_desired=yes" "实例 B 开启后 gate_desired=yes"
expect_gate 1 "两实例持有后假闸=1"
expect_state desired true "两实例持有后 desired=true"
expect_gate_since_contains "hold pid=" "gate.log 记录第二连接 hold"
expect_gate_since_contains "count=2" "gate.log 第二连接 hold count=2（引用计数）"
expect_gate_since_not_contains "pmset-write target=1" "第二连接 hold 不重复写 pmset（count 2 只写 state）"
run_cli stop
expect_preview "场景16 A stop" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "实例 A stop 第二拍 exit 0"
if wait_status '^gate_last_result=applied' 15 "$PORT"; then ok "实例 A stop gate_last_result=applied"; else fail "实例 A stop 终态超时"; fi
wait_status '^gate_lease=none' 15 "$PORT" || true
STATUS_A="$(send status)"
assert_contains "$STATUS_A" "protecting=no" "实例 A stop 后 protecting=no"
assert_contains "$STATUS_A" "gate_lease=none" "实例 A stop 后 gate_lease=none"
assert_contains "$STATUS_A" "sleep_guard=on" "实例 A stop 后另一实例仍持有 → 假闸仍 on"
expect_gate 1 "实例 A 释放非最后持有者：假闸仍=1"
expect_state desired true "实例 A 释放非最后持有者：desired 保持 true"
expect_gate_since_contains "release pid=" "gate.log 记录 A 释放"
expect_gate_since_contains "count=1" "gate.log A 释放后 count=1（另一实例仍在）"
CLI_PORT="$PORT_B"
run_cli stop
expect_preview "场景16 B stop" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
CLI_PORT=""
assert_eq "$CLI_RC" "0" "实例 B stop 第二拍 exit 0"
if wait_status '^gate_last_result=applied' 15 "$PORT_B"; then ok "实例 B stop gate_last_result=applied"; else fail "实例 B stop 终态超时"; fi
if wait_status '^sleep_guard=off' 15 "$PORT_B"; then ok "实例 B stop 后假闸 off"; else fail "实例 B stop 后假闸未 off"; fi
wait_status '^gate_lease=none' 15 "$PORT_B" || true
STATUS_B="$(send_b status)"
assert_contains "$STATUS_B" "protecting=no" "实例 B stop 后 protecting=no"
assert_contains "$STATUS_B" "sleep_guard=off" "实例 B stop 后 sleep_guard=off"
assert_contains "$STATUS_B" "gate_lease=none" "实例 B stop 后 gate_lease=none"
assert_contains "$STATUS_B" "gate_last_result=applied" "实例 B stop 后 gate_last_result=applied"
expect_gate 0 "最后持有者释放后假闸=0"
expect_state desired false "最后持有者释放后 desired=false"
expect_state gate_owned false "最后持有者释放后 gate_owned=false"
expect_resume_key false "最后停止后本地 resume 键=false"
# 重复 stop 幂等（无闸可撤 → 不两拍，直接 sweep 清 desired）
CLI_PORT="$PORT_B"
run_cli stop
CLI_PORT=""
assert_eq "$CLI_RC" "0" "重复 stop（B）exit 0"
assert_not_contains "$CLI_OUT" "needs_user_auth" "重复 stop（B）不进两拍"
assert_contains "$CLI_OUT" "protecting=no" "重复 stop（B）protecting=no"
run_cli stop
assert_eq "$CLI_RC" "0" "重复 stop（A）exit 0"
assert_not_contains "$CLI_OUT" "needs_user_auth" "重复 stop（A）不进两拍"
sleep 0.4
expect_gate 0 "重复 stop 后假闸保持 0"
expect_state desired false "重复 stop 后 desired=false"
STATUS_B="$(send_b status)"
assert_contains "$STATUS_B" "gate_lease=none" "重复 stop 后 gate_lease=none"
assert_contains "$STATUS_B" "protecting=no" "重复 stop 后 protecting=no"
force_cleanup_app

section "场景 18：伪造 resume 不产生 hold/不弹闸（desired 唯一授权）"
# 18A：desired=false + 本地伪造 resume=true + battery，auto-allow 启动 → 不 hold、不弹窗、清键
reset_service_world
defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
defaults write "$DOMAIN" keepAliveMode -string battery
mark_gate
reset_app_env
APP_CONFIRM="allow"
launch_app s18A
sleep 2
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "18A 伪造 resume：phase=stopped"
assert_contains "$STATUS" "protecting=no" "18A 伪造 resume：protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "18A 伪造 resume：sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "18A 伪造 resume：gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "18A 伪造 resume：gate_desired=no"
assert_contains "$STATUS" "gate_service=ready" "18A 伪造 resume：gate_service=ready"
assert_contains "$STATUS" "mode=battery" "18A 伪造 resume：mode=battery"
assert_match "$STATUS" "^gate_pending=$" "18A 伪造 resume：gate_pending 空"
expect_gate 0 "18A 伪造 resume：假闸=0"
expect_state desired false "18A 伪造 resume：state.desired=false"
expect_state gate_owned false "18A 伪造 resume：state.gate_owned=false"
expect_resume_key false "18A 伪造 resume：本地 resume 键已被清"
expect_shell_contains "resume-denied reason=desired-false" "18A shell.log resume-denied reason=desired-false"
expect_shell_not_contains "gate-confirm" "18A 即使 auto-allow 也不弹确认窗（无 gate-confirm）"
expect_shell_not_contains "action=hold" "18A 无 hold 写入"
expect_gate_since_not_contains "hold pid=" "18A gate.log 无 hold"
expect_gate_since_not_contains "pmset-write target=1" "18A gate.log 无写闸 1"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "18A 不应起引擎"; else ok "18A 未起引擎"; fi

# 18B：desired=true（上次显式持有未释放）+ kill -9 → 本地写 resume=true → 重启自动 hold（无确认窗）
reset_service_world
launch_app s18B
run_cli start
expect_preview "场景18B 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "18B 准备假闸=1"
expect_state desired true "18B 准备 desired=true"
kill_app_9
wait_gate_value 0 3 || true
expect_state desired true "18B kill -9 后 desired 保留 true"
cleanup_crash_children
defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
mark_gate
reset_app_env
APP_CONFIRM="cancel"
launch_app s18B-resume
if wait_status '^gate_lease=held' 15; then ok "18B desired=true 重启自动 hold gate_lease=held"; else fail "18B 自动恢复租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_desired=yes' 15; then ok "18B 自动恢复 gate_desired=yes"; else fail "18B gate_desired=yes 超时"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "18B 自动恢复 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "18B 自动恢复 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "18B 自动恢复 gate_lease=held"
assert_contains "$STATUS" "phase=running" "18B 自动恢复 phase=running"
expect_gate 1 "18B 自动恢复假闸=1"
expect_state desired true "18B 自动恢复 desired=true"
expect_shell_contains "resume-allowed" "18B shell.log resume-allowed"
expect_shell_not_contains "gate-confirm" "18B 自动恢复无确认窗（无 gate-confirm）"
expect_shell_contains "gate-write path=service action=hold source=resume result=applied" "18B 自动 hold source=resume applied"
expect_gate_since_contains "hold pid=" "18B gate.log 有 hold"
expect_gate_since_contains "reason=resume" "18B gate.log hold reason=resume"

# 18C：显式 quit → desired=false → 重启拒绝并清键；手动两拍 start 仍可开启
reset_service_world
launch_app s18C
run_cli start
expect_preview "场景18C 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
QUIT_PID_18C="$APP_PID"
run_cli quit
expect_preview "场景18C quit" "确认窗" "退出 ClamAwake"
run_cli quit
if [ "$CLI_RC" = "0" ] || [ "$CLI_RC" = "3" ]; then ok "18C quit 第二拍返回（exit ${CLI_RC}）"; else fail "18C quit 第二拍异常 exit ${CLI_RC}"; fi
if wait_pid_gone "$QUIT_PID_18C" 8; then ok "18C quit 后 App 退出"; else fail "18C quit 后 App 未退出"; fi
wait "$QUIT_PID_18C" 2>/dev/null || true
APP_PID=""
wait_gate_value 0 3 || true
expect_gate 0 "18C quit 后假闸=0"
expect_state desired false "18C quit 后 state.desired=false"
expect_state gate_owned false "18C quit 后 state.gate_owned=false"
defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
defaults write "$DOMAIN" keepAliveMode -string battery
mark_gate
reset_app_env
APP_CONFIRM="cancel"
launch_app s18C-after
sleep 2
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "18C quit 后重启伪造 resume：phase=stopped"
assert_contains "$STATUS" "protecting=no" "18C quit 后重启伪造 resume：protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "18C quit 后重启伪造 resume：sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "18C quit 后重启伪造 resume：gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "18C quit 后重启伪造 resume：gate_desired=no"
expect_gate 0 "18C quit 后重启伪造 resume：假闸=0"
expect_state desired false "18C quit 后重启伪造 resume：desired=false"
expect_resume_key false "18C quit 后重启伪造 resume：resume 键已清"
expect_shell_contains "resume-denied reason=desired-false" "18C shell.log resume-denied reason=desired-false"
expect_shell_not_contains "gate-confirm" "18C 重启被拒无确认窗"
expect_gate_since_not_contains "hold pid=" "18C 重启被拒无 hold"
# 手动 start 走两拍仍可开启
force_cleanup_app
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
APP_CONFIRM="allow"
launch_app s18C-manual
run_cli start
expect_preview "场景18C 手动 start" "确认窗" "无需输入管理员密码"
run_cli start
if wait_status '^gate_lease=held' 15; then ok "18C quit 被拒后手动 start 仍可持租约"; else fail "18C 手动 start 超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_last_result=applied' 15 || true
wait_status '^gate_desired=yes' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "18C 手动 start protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "18C 手动 start sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "18C 手动 start gate_lease=held"
assert_contains "$STATUS" "gate_last_result=applied" "18C 手动 start gate_last_result=applied"
expect_gate 1 "18C 手动 start 假闸=1"
expect_shell_contains "gate-confirm action=hold source=start result=allowed" "18C 手动 start 确认窗 allowed"
expect_gate_since_contains "hold pid=" "18C 手动 start 有 hold"

# 18D：desired=false 的 plugged 恢复不涉闸（按本地键恢复保活，无 hold）
reset_service_world
defaults write "$DOMAIN" keepAliveMode -string plugged
defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
mark_gate
reset_app_env
APP_CONFIRM="cancel"
launch_app s18D
if wait_status '^protecting=yes' 15; then ok "18D plugged 按本地键恢复 protecting=yes"; else fail "18D plugged 恢复超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
sleep 0.8
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "18D 恢复 mode=plugged"
assert_contains "$STATUS" "protecting=yes" "18D 恢复 protecting=yes"
assert_contains "$STATUS" "sleep_guard=off" "18D 恢复不涉闸 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "18D 恢复 gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "18D 恢复 gate_desired=no"
assert_contains "$STATUS" "phase=running" "18D 恢复 phase=running"
expect_gate 0 "18D 恢复假闸=0"
expect_state desired false "18D 恢复 desired=false"
expect_shell_contains "resume-allowed" "18D shell.log resume-allowed"
expect_shell_not_contains "gate-confirm" "18D 恢复无确认窗"
expect_shell_not_contains "action=hold" "18D 恢复无 hold 日志"
expect_gate_since_not_contains "hold pid=" "18D gate.log 无 hold"
expect_gate_since_not_contains "pmset-write target=1" "18D gate.log 无写闸 1"
send stop >/dev/null
if wait_status '^protecting=no' 10; then ok "18D 停止 plugged 保活"; else fail "18D 停止超时"; fi
sleep 0.6
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=no" "18D stop 后 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "18D stop 后 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "18D stop 后 gate_lease=none"
expect_gate 0 "18D stop 后假闸仍=0"
expect_state desired false "18D stop 后 desired=false"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "18D stop 后引擎仍在"; else ok "18D stop 后引擎已退出"; fi
force_cleanup_app

section "场景 19：desired 生命周期 + 写失败回滚（daemon state.desired 权威）"
# 19A：start→true；stop→false；mode plugged→false；mode battery→true；daemon kill -9 对账保持 true；kill -9 App 保持 true
reset_service_world
launch_app s19-seq
run_cli start
expect_preview "场景19 序列 start#1" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_state desired true "19：显式 start 成功 → desired=true"
run_cli stop
expect_preview "场景19 序列 stop#1" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
wait_status '^gate_last_result=applied' 15 || true
wait_status '^phase=stopped' 12 || true
expect_state desired false "19：显式 stop 成功 → desired=false"
run_cli start
expect_preview "场景19 序列 start#2" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_state desired true "19：再次 start → desired=true"
run_cli mode plugged
expect_preview "场景19 序列 mode plugged" "确认窗" "切换到只在充电时不睡"
run_cli mode plugged
wait_status '^mode=plugged' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_state desired false "19：mode plugged 显式释放 → desired=false"
run_cli mode battery
expect_preview "场景19 序列 mode battery" "确认窗" "无需输入管理员密码"
run_cli mode battery
wait_status '^mode=battery' 15 || true
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_state desired true "19：mode battery 显式 hold → desired=true"
# daemon kill -9 → launchd 重启 → 启动对账（owned→off，desired 保留 true）→ App 重连恢复
HOST_PID_19="$(pgrep -x ClamAwakeGateTestHost | head -n 1 || true)"
mark_gate
kill -KILL "$HOST_PID_19"
NEW_HOST_19=""
for i in $(seq 1 60); do
    cand="$(pgrep -x ClamAwakeGateTestHost | head -n 1 || true)"
    if [ -n "$cand" ] && [ "$cand" != "$HOST_PID_19" ]; then NEW_HOST_19="$cand"; break; fi
    sleep 0.1
done
if [ -n "$NEW_HOST_19" ]; then ok "19：daemon 被 kill -9 后 launchd 拉起新 host"; else fail "19：daemon 未被拉起"; fi
if wait_status '^gate_lease=held' 12; then ok "19：daemon 重启后 App 重连恢复租约"; else fail "19：daemon 重启后重连超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_desired=yes' 10 || true
expect_state desired true "19：daemon kill -9 重启对账后 desired 保持 true"
expect_state gate_owned true "19：App 重连后 state.gate_owned=true"
expect_gate 1 "19：daemon 重启+重连后假闸=1"
expect_gate_since_contains "reconcile state=owned action=off result=ok desired=kept" "19：gate.log 对账记录 desired=kept"
expect_gate_since_contains "reason=reconnect" "19：gate.log 重连 hold reason=reconnect"
mark_gate
kill_app_9
if wait_gate_value 0 3; then ok "19：kill -9 App 后假闸归 0"; else fail "19：kill -9 App 后假闸未归 0"; fi
expect_state desired true "19：kill -9 App 后 desired 保持 true"
expect_state gate_owned false "19：kill -9 App 后 gate_owned=false"
expect_gate_since_contains "disconnect-release" "19：gate.log disconnect-release"
expect_gate_since_contains "desired=kept" "19：gate.log disconnect desired=kept"
cleanup_crash_children

# 19B：start 取消/超时后 desired 仍 false（取消在 19，超时在场景 3 亦有断言）
force_cleanup_app
bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host
APP_CONFIRM="cancel"
launch_app s19-cancel
run_cli start
expect_preview "场景19 取消 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_last_result=cancelled' 15 || true
expect_state desired false "19：start 取消后 desired=false"
expect_state gate_owned false "19：start 取消后 gate_owned=false"
expect_gate 0 "19：start 取消后假闸=0"

# 19C：hold 写失败（--fail-write hold）→ desired 回滚为调用前值 false
force_cleanup_app
bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host "--fail-write" "hold"
APP_CONFIRM="allow"
launch_app s19-holdfail
mark_gate
run_cli start
expect_preview "场景19 hold 写失败 start" "确认窗" "无需输入管理员密码"
run_cli start
assert_eq "$CLI_RC" "0" "hold 写失败场景第二拍 exit 0"
if wait_status '^gate_last_result=failed' 15; then ok "hold 写失败：gate_last_result=failed"; else fail "hold 写失败终态超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^phase=stopped' 10 || true
sleep 0.4
STATUS="$(send status)"
assert_contains "$STATUS" "phase=stopped" "hold 写失败：开启回滚 phase=stopped"
assert_contains "$STATUS" "protecting=no" "hold 写失败：protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "hold 写失败：sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "hold 写失败：gate_lease=none"
assert_contains "$STATUS" "gate_last_result=failed" "hold 写失败：gate_last_result=failed"
assert_contains "$STATUS" "gate_desired=no" "hold 写失败：gate_desired=no"
expect_gate 0 "hold 写失败：假闸=0"
expect_state desired false "19：hold 写失败 → desired 回滚为调用前值 false"
expect_state gate_owned false "19：hold 写失败 → gate_owned 回滚 false"
expect_resume_key false "hold 写失败：resume 键清"
expect_shell_contains "gate-confirm action=hold source=start result=allowed" "hold 写失败：确认窗已允许后 RPC 失败"
expect_shell_contains "gate-write path=service action=hold source=cli result=failed" "hold 写失败：shell.log hold failed"
expect_gate_since_contains "pmset-write target=1 ok=false" "19：gate.log 记录 pmset 1 写失败"
expect_gate_since_contains "result=failed" "19：gate.log hold 失败记录"
expect_gate_since_not_contains "result=ok" "19：hold 失败无成功 hold"

# 19D：release pmset 0 失败（--fail-write release）→ desired 已 false、gate_owned 保留 true；重启 host 对账清 owned
force_cleanup_app
bootout_host
write_state false false
set_gate 0
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
reset_app_env
start_host "--fail-write" "release"
APP_CONFIRM="allow"
launch_app s19-relfail
mark_gate
run_cli start
expect_preview "场景19 release 写失败准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "release 失败准备：protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "release 失败准备：sleep_guard=on"
expect_gate 1 "release 失败准备：假闸=1"
expect_state desired true "release 失败准备：desired=true"
expect_state gate_owned true "release 失败准备：gate_owned=true"
run_cli stop
expect_preview "场景19 release 写失败 stop" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "release 写失败场景第二拍 exit 0"
if wait_status '^gate_last_result=failed' 15; then ok "release 写失败：gate_last_result=failed"; else fail "release 写失败终态超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_pending=$' 8 || true
sleep 0.4
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "release 写失败：保活继续 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "release 写失败：假闸仍 on（关闭未发生）"
assert_contains "$STATUS" "gate_lease=none" "release 写失败：租约已从本连接释放（客户端丢连接）"
assert_contains "$STATUS" "gate_last_result=failed" "release 写失败：gate_last_result=failed"
assert_contains "$STATUS" "gate_desired=no" "release 写失败：gate_desired=no（desired 已落盘 false）"
assert_contains "$STATUS" "phase=running" "release 写失败：phase=running"
expect_gate 1 "release 写失败：假闸仍=1"
expect_state desired false "19：release pmset 0 失败 → desired 已落盘 false"
expect_state gate_owned true "19：release pmset 0 失败 → gate_owned 保留 true 待对账"
expect_shell_contains "gate-write path=service action=release source=cli result=failed" "release 写失败：shell.log release failed"
expect_gate_since_contains "release pid=" "19：gate.log 记录 release 尝试"
expect_gate_since_contains "desired=false" "19：gate.log release desired=false"
expect_gate_since_contains "result=failed" "19：gate.log release result=failed"
# 重启 host（正常 writer）：启动对账 owned → 撤闸并清 owned
mark_gate
force_cleanup_app
cleanup_crash_children
bootout_host
start_host
if wait_gate_value 0 5; then ok "release 失败残留后重启 host：启动对账撤闸假闸=0"; else fail "重启 host 后假闸未归 0"; fi
expect_state gate_owned false "19：启动对账清 gate_owned=false"
expect_state desired false "19：启动对账后 desired 仍 false"
expect_gate_since_contains "reconcile state=owned action=off result=ok desired=kept" "19：gate.log 对账撤残留 owned 成功"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "19 收尾测试引擎残留"; else ok "19 收尾无引擎残留"; fi

note "desired 生命周期其余读数：自动停止后 false（场景 9 已断言 state.desired=false）；quit 后 false（场景 7/18C 已断言）"

section "场景 20：C-2 回归——desired=false + plugged 恢复 → 重试前改档 battery + 提供引擎，不得静默 hold"
# 评审 C-2：旧实现 allowPlugged 首试失败 → 2.5s 重试直接 startKeepAlive(.resume)，期间把本地 keepAliveMode
# 改成 battery 后，重试进入 running 时以 .resume 直接服务 hold、无确认窗（desired=false 也能开闸）。
# 修复后：重试必须重新 evaluateResume（现读 desired + mode），desired=false 时 denyClear（清键、不 hold）。
reset_service_world
defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
defaults write "$DOMAIN" keepAliveMode -string plugged
cp "$HERE/GateTestSupport/fake-engine.sh" "$DEFERRED_ENGINE_SRC"
chmod 755 "$DEFERRED_ENGINE_SRC"
rm -f "$DEFERRED_ENGINE"
ENGINE_FOR_APP="$DEFERRED_ENGINE"
APP_CONFIRM="cancel"
launch_app s20-c2
ENGINE_FOR_APP=""
if wait_status '^phase=failed' 5; then ok "C-2 首次恢复：假引擎缺失 → phase=failed 触发重试"; else fail "C-2 首次恢复未进入 phase=failed（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "mode=plugged" "C-2 首次恢复 mode=plugged"
assert_contains "$STATUS" "protecting=no" "C-2 首次恢复 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "C-2 首次恢复 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "C-2 首次恢复 gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "C-2 首次恢复 gate_desired=no（desired=false）"
expect_gate 0 "C-2 首次恢复假闸=0"
expect_state desired false "C-2 首次恢复 state.desired=false"
expect_shell_contains "resume-allowed" "C-2 首次 allowPlugged 记录 resume-allowed"
expect_shell_not_contains "gate-confirm" "C-2 首次恢复无确认窗"
mark_gate
# 在 2.5s 重试前：本地改档 battery 并提供 fake engine（复现评审路径）
defaults write "$DOMAIN" keepAliveMode -string battery
cp "$DEFERRED_ENGINE_SRC" "$DEFERRED_ENGINE"
chmod 755 "$DEFERRED_ENGINE"
if wait_file_contains "$SHELL_LOG" "resume-denied reason=desired-false" 6; then
    ok "C-2 2.5s 重试重新评估 → resume-denied reason=desired-false"
else
    fail "C-2 重试未出现 resume-denied reason=desired-false（shell.log 尾部：$(tail -5 "$SHELL_LOG" 2>/dev/null | tr '\n' ' ')）"
fi
sleep 0.8
STATUS="$(send status)"
assert_contains "$STATUS" "mode=battery" "C-2 重试后本地 mode=battery 生效"
assert_contains "$STATUS" "protecting=no" "C-2 重试后保护未起 protecting=no"
assert_contains "$STATUS" "sleep_guard=off" "C-2 重试后闸未落 sleep_guard=off"
assert_contains "$STATUS" "gate_lease=none" "C-2 重试后无租约 gate_lease=none"
assert_contains "$STATUS" "gate_desired=no" "C-2 重试后 gate_desired=no"
assert_match "$STATUS" "^gate_pending=$" "C-2 重试后 gate_pending 空"
expect_gate 0 "C-2 重试后假闸=0（无静默开闸）"
expect_state desired false "C-2 重试后 state.desired=false"
expect_state gate_owned false "C-2 重试后 state.gate_owned=false"
expect_resume_key false "C-2 重试被拒后本地 resume 键已清"
expect_shell_contains "resume-allowed" "C-2 shell.log 有首次 resume-allowed"
expect_shell_contains "resume-denied reason=desired-false" "C-2 shell.log 有 resume-denied reason=desired-false"
expect_shell_not_contains "gate-confirm" "C-2 全程无确认窗（CONFIRM=cancel 也不参与）"
expect_shell_not_contains "gate-write path=service action=hold" "C-2 无 service hold 写入"
expect_gate_since_not_contains "hold pid=" "C-2 gate.log 无 hold"
expect_gate_since_not_contains "pmset-write target=1" "C-2 gate.log 无写闸 1"
if pgrep -f "$DEFERRED_ENGINE" >/dev/null 2>&1; then fail "C-2 重试被拒后不应起假引擎"; else ok "C-2 重试被拒后未起假引擎"; fi
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "C-2 不得启动真实 vd-engine"; else ok "C-2 未启动真实 vd-engine（无虚拟屏）"; fi
force_cleanup_app
rm -f "$DEFERRED_ENGINE" "$DEFERRED_ENGINE_SRC"

section "场景 21：I-1 回归——重连中 CLI stop 确认取消 → 重连继续、lease/gate 恢复、gate_pending 不卡 apply"
# 评审 I-1：旧实现 requestStop/requestMode/requestQuit 开头 cancelReconnect()；重连期间 CLI stop
# 第二拍确认被取消后，重连已被终止 → 保活继续但 lease/gate 丢失且 applying 卡死（gate_pending=apply）。
# 复现设计（确定性，不与 launchd 重启赛跑）：
#   ① allow 建立租约 + desired=true；以 CONFIRM=cancel 重启 App（desired=true + resume=true 自动 hold，无确认窗）；
#   ② 停止正常 host，并以 --fail-write hold 拉起测试 host：App 进入重连（applying=true、gate_pending=apply、
#      lease=none、假闸=0），重连 hold 因写闸失败持续重试而不会在确认窗期间提前成功；
#   ③ kill -9 该 host 由 launchd 拉起（同参数 fail-write hold；重连仍在进行）；
#   ④ CLI stop 两拍：首拍 exit 5 预告确认窗，第二拍确认窗自动 cancel（CONFIRM=cancel）；
#   ⑤ 恢复普通 host：重连必须继续并成功 hold → lease/gate 恢复、gate_pending 清空、保护未丢。
reset_service_world
reset_app_env
APP_CONFIRM="allow"
launch_app s21-seed
run_cli start
expect_preview "场景21 准备 start" "确认窗" "无需输入管理员密码"
run_cli start
wait_status '^gate_lease=held' 15 || true
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
expect_gate 1 "21 准备假闸=1"
expect_state desired true "21 准备 desired=true"
expect_resume_key true "21 准备本地 resume 键=true"
# 以 CONFIRM=cancel 重启 App：desired=true + resume=true → 自动 hold（无确认窗），供后续确认自动取消
kill_app_9
wait_gate_value 0 3 || true
cleanup_crash_children
reset_app_env
APP_CONFIRM="cancel"
launch_app s21-cancel
if wait_status '^gate_lease=held' 15; then ok "21 CONFIRM=cancel 模式经 resume 自动持租约"; else fail "21 CONFIRM=cancel 模式自动恢复租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
wait_status '^gate_desired=yes' 15 || true
wait_status '^gate_last_result=applied' 15 || true
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "21 准备 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "21 准备 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "21 准备 gate_lease=held"
expect_gate 1 "21 准备假闸=1"
expect_state desired true "21 准备 desired=true"
expect_shell_contains "resume-allowed" "21 cancel 模式 resume-allowed"
expect_shell_not_contains "gate-confirm" "21 cancel 模式启动无确认窗"
# 停止正常 host，并以 --fail-write hold 拉起测试 host，使 App 重连持续失败但保持 applying=true
HOST_PID_21="$(pgrep -x ClamAwakeGateTestHost | head -n 1 || true)"
mark_gate
bootout_host
write_state false true
start_host "--fail-write" "hold"
if wait_status '^gate_pending=apply' 5; then ok "21 host 停止后 App 进入重连 gate_pending=apply"; else fail "21 未进入重连 gate_pending=apply（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "21 重连中 protecting=yes"
assert_contains "$STATUS" "gate_lease=none" "21 重连中 gate_lease=none"
assert_contains "$STATUS" "gate_pending=apply" "21 重连中 gate_pending=apply"
assert_contains "$STATUS" "gate_desired=yes" "21 重连中 gate_desired=yes"
expect_gate 0 "21 重连中假闸=0（hold 写失败，无闸）"
# kill -9 测试 host → launchd 以同参数（fail-write hold）拉起；App 重连仍在进行
HOST_PID_21B="$(pgrep -x ClamAwakeGateTestHost | head -n 1 || true)"
SELFCHECK_BEFORE_21="$(grep -c 'self-check ok' "$GATE_LOG" 2>/dev/null || true)"
SELFCHECK_BEFORE_21="${SELFCHECK_BEFORE_21:-0}"
kill -KILL "$HOST_PID_21B"
for i in $(seq 1 80); do
    NOW_SC_21="$(grep -c 'self-check ok' "$GATE_LOG" 2>/dev/null || true)"
    NOW_SC_21="${NOW_SC_21:-0}"
    if [ "$NOW_SC_21" -gt "$SELFCHECK_BEFORE_21" ]; then break; fi
    sleep 0.1
done
sleep 0.25
STATUS="$(send status)"
assert_contains "$STATUS" "gate_pending=apply" "21 kill -9 host 重启后仍在重连（gate_pending=apply）"
assert_contains "$STATUS" "gate_lease=none" "21 kill -9 host 重启后 gate_lease=none"
expect_gate 0 "21 kill -9 host 重启后假闸仍=0"
# CLI stop 两拍：首拍预告确认窗（服务模式），第二拍确认窗自动 cancel
run_cli stop
expect_preview "场景21 重连中 stop" "确认窗" "关闭保活并恢复系统默认睡眠"
run_cli stop
assert_eq "$CLI_RC" "0" "21 重连中 stop 第二拍 exit 0"
# 确认取消后立即恢复普通 host：重连必须继续并在后续尝试成功 hold
bootout_host
start_host
if wait_file_contains "$SHELL_LOG" "gate-lease-restored" 10; then ok "21 确认取消后重连继续并 gate-lease-restored"; else fail "21 重连未恢复（shell.log 尾部：$(tail -5 "$SHELL_LOG" 2>/dev/null | tr '\n' ' ')）"; fi
if wait_status '^gate_lease=held' 10; then ok "21 恢复后 gate_lease=held"; else fail "21 恢复后租约超时（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
if wait_status '^gate_last_result=applied' 10; then ok "21 恢复后 gate_last_result=applied"; else fail "21 恢复后 gate_last_result 未 applied"; fi
if wait_status '^gate_pending=$' 5; then ok "21 gate_pending 不卡 apply（恢复后为空）"; else fail "21 gate_pending 卡在 apply（$(printf '%s' "$LAST_STATUS" | tr '\n' ' ')）"; fi
sleep 0.5
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "21 恢复后 protecting=yes"
assert_contains "$STATUS" "sleep_guard=on" "21 恢复后 sleep_guard=on"
assert_contains "$STATUS" "gate_lease=held" "21 恢复后 gate_lease=held"
assert_contains "$STATUS" "gate_last_result=applied" "21 恢复后 gate_last_result=applied"
assert_contains "$STATUS" "gate_desired=yes" "21 恢复后 gate_desired=yes"
assert_contains "$STATUS" "phase=running" "21 恢复后 phase=running"
assert_match "$STATUS" "^gate_pending=$" "21 恢复后 gate_pending 空"
expect_gate 1 "21 恢复后假闸=1"
expect_state desired true "21 恢复后 desired=true"
expect_state gate_owned true "21 恢复后 state.gate_owned=true"
expect_shell_contains "gate-confirm action=release source=stop result=cancelled" "21 shell.log 记录 stop 确认取消"
expect_shell_not_contains "gate-lease-lost action=rollback" "21 未因取消回滚保活"
GATE_SINCE_21="$(gate_since_mark)"
if printf '%s' "$GATE_SINCE_21" | grep -qE 'reconcile state=(owned|clean)'; then ok "21 gate.log 记录 host 重启对账"; else fail "21 gate.log 缺 host 重启对账记录"; fi
assert_contains "$GATE_SINCE_21" "reason=reconnect" "21 gate.log 重连 hold reason=reconnect"
assert_contains "$GATE_SINCE_21" "result=ok" "21 gate.log 重连最终 hold 成功"
assert_contains "$GATE_SINCE_21" "pmset-write target=1 ok=false" "21 gate.log 记录 fail-write hold 失败（重连持续中）"
# 等待 1.2s 再核：保护/租约仍在，未在取消后丢失
sleep 1.2
STATUS="$(send status)"
assert_contains "$STATUS" "protecting=yes" "21 1.2s 后保护仍在"
assert_contains "$STATUS" "sleep_guard=on" "21 1.2s 后闸仍 on"
assert_contains "$STATUS" "gate_lease=held" "21 1.2s 后租约仍 held"
assert_match "$STATUS" "^gate_pending=$" "21 1.2s 后 gate_pending 仍空"
expect_gate 1 "21 1.2s 后假闸仍=1"
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then ok "21 假引擎仍在运行（保护未停）"; else fail "21 假引擎不应退出"; fi
force_cleanup_app

section "场景 17：收尾核对（真实系统零改动 + 无测试残留）"
force_cleanup_app
cleanup_crash_children
bootout_host
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
defaults delete "$OTHER_BUNDLE_ID" >/dev/null 2>&1 || true
sleep 0.6
if /bin/launchctl print "gui/$UID_NUM/$LABEL" >/dev/null 2>&1; then fail "gui 域测试 job 已 bootout"; else ok "gui 域测试 job 已 bootout"; fi
if pgrep -x ClamAwakeGateTestHost >/dev/null 2>&1; then fail "无测试 host 残留进程"; else ok "无测试 host 残留进程"; fi
if pgrep -f "$APP/Contents/MacOS/ClamAwake" >/dev/null 2>&1; then fail "无测试 App 残留进程"; else ok "无测试 App 残留进程"; fi
if pgrep -f "$FAKE_ENGINE" >/dev/null 2>&1; then fail "无测试引擎残留进程"; else ok "无测试引擎残留进程"; fi
read_production_after
assert_eq "$PROD_PMSET_AFTER" "$PROD_PMSET_BEFORE" "真实 pmset SleepDisabled 测试前后不变（$(printf '%s' "$PROD_PMSET_AFTER" | tr '\t' ' ')）"
if printf '%s' "$PROD_PMSET_AFTER" | grep -qE 'SleepDisabled[[:space:]]+1'; then ok "真实 SleepDisabled 仍为 1"; else fail "真实 SleepDisabled 非 1（${PROD_PMSET_AFTER}）"; fi
assert_eq "$PROD_APP_PID_AFTER" "$PROD_APP_PID_BEFORE" "生产 ClamAwake pid 未变（${PROD_APP_PID_BEFORE}）"
assert_eq "$PROD_ENGINE_PID_AFTER" "$PROD_ENGINE_PID_BEFORE" "生产 vd-engine pid 未变（${PROD_ENGINE_PID_BEFORE}）"
assert_eq "$PROD_APP_MTIME_AFTER" "$PROD_APP_MTIME_BEFORE" "/Applications/ClamAwake.app mtime 未变"
assert_eq "$PROD_APP_HASH_AFTER" "$PROD_APP_HASH_BEFORE" "/Applications/ClamAwake.app 全量 sha256 未变"
if [ "$PROD_LIB_AFTER" = "$PROD_LIB_BEFORE" ]; then ok "/Library 无新增 ClamAwake 文件（前后均：$(printf '%s' "$PROD_LIB_AFTER" | tr '\n' ' ')）"; else fail "/Library 出现新增/变化：before=[$PROD_LIB_BEFORE] after=[$PROD_LIB_AFTER]"; fi
assert_eq "$PROD_SYSTEM_JOB_AFTER" "absent" "系统域无 com.clamawake.gate"
assert_eq "$PROD_SYSTEM_JOB_BEFORE" "absent" "系统域测试前亦无 com.clamawake.gate"
case "$TMP" in /tmp/clamawake-gate-e2e.*) rm -rf "$TMP" ;; esac
if [ -e "$TMP" ]; then fail "临时目录已清理（${TMP}）"; else ok "临时目录已清理（含 App 副本/host/pin/state/假闸/日志）"; fi
if defaults read "$DOMAIN" 2>/dev/null | grep -q '='; then fail "测试 defaults domain 已清理（仍有键）"; else ok "测试 defaults domain 已清理（${DOMAIN}，无残留键）"; fi
if defaults read "$OTHER_BUNDLE_ID" 2>/dev/null | grep -q '='; then fail "另一 App defaults domain 已清理（仍有键）"; else ok "另一 App defaults domain 已清理（${OTHER_BUNDLE_ID}，无残留键）"; fi

echo
echo "==================== 汇总 ===================="
echo "PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -ne 0 ]; then
    echo "失败项："
    for f in "${FAIL_LINES[@]}"; do echo " - $f"; done
    exit 1
fi
echo "gate-service-e2e：场景 1–21 全绿"


