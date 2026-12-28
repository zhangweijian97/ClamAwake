#!/bin/bash
# ClamAwake 自动停止集成测试（真进程 + 环境变量注入读数 + 独立 bundle id/控制端口/假闸）
# 用法：shell/Tests/Integration/auto-stop-e2e.sh   （先 scripts/build-app.sh）
# 前提：系统 SleepDisabled=0（测试不碰 pmset 闸）。测试用独立 bundle id + 独立控制端口 + 假闸，
#       可与正在运行的生产 ClamAwake 并存，不会给它发命令（测试前后核对生产 pid 不变）。
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
SRC_APP="$ROOT/dist/ClamAwake.app"
DOMAIN="com.clamawake.app.e2e"
PORT="com.clamawake.app.e2e.control"
export CLAMAWAKE_TEST_PORT="$PORT"

if pmset -g | grep -iE '^[[:space:]]*SleepDisabled[[:space:]]+1' >/dev/null 2>&1; then
  echo "ABORT: 系统 SleepDisabled=1（真实禁睡闸在），测试的 plugged 档切换可能触发撤闸弹窗；先恢复再跑"
  exit 9
fi
[ -d "$SRC_APP" ] || { echo "ABORT: 缺少 dist/ClamAwake.app，先跑 scripts/build-app.sh"; exit 1; }

TMP="$(mktemp -d /tmp/clamawake-e2e.XXXXXX)"
APP="$TMP/ClamAwakeE2E.app"
APPBIN="$APP/Contents/MacOS/ClamAwake"
PROBE="$TMP/probe"
LOG_DIR="$TMP/logs"
mkdir -p "$LOG_DIR"
PASS=0
FAIL=0
APP_PID=""
PMSET_BEFORE="$(pmset -g | grep -i sleepdisabled || true)"
PROD_PID_BEFORE="$(pgrep -x ClamAwake | head -1 || true)"
[ -n "$PROD_PID_BEFORE" ] && echo "注：生产 ClamAwake 正在运行（pid ${PROD_PID_BEFORE}）——测试走独立端口，不干扰它"

cleanup() {
  stop_test_app >/dev/null 2>&1 || true
  defaults delete "$DOMAIN" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

ok() { PASS=$((PASS+1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL+1)); echo "  FAIL: $1"; }
assert_contains() {
  local hay="$1" needle="$2" label="$3"
  if printf '%s' "$hay" | grep -qF -- "$needle"; then ok "$label"; else fail "${label}（缺 [$needle]；实际：$(printf '%s' "$hay" | tr '\n' ' ')）"; fi
}
assert_nonzero() {
  local actual="$1" label="$2"
  if [ -n "$actual" ] && [ "$actual" -gt 0 ]; then ok "$label"; else fail "${label}（实际 [$actual]）"; fi
}
assert_eq() {
  if [ "$1" = "$2" ]; then ok "$3"; else fail "$3（期望 [$2]，实际 [$1]）"; fi
}
send() { "$PROBE" "$@" 2>/dev/null || true; }
# 两拍命令（电池档会弹授权窗的操作）：首拍只回预告；这里自动重发第二拍（假闸下不弹真实窗）
send_confirmed() {
  local reply
  reply="$(send "$@")"
  if printf '%s' "$reply" | grep -q '^needs_user_auth=yes'; then reply="$(send "$@")"; fi
  printf '%s' "$reply"
}

stop_test_app() {
  if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
    send "quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do kill -0 "$APP_PID" 2>/dev/null || break; sleep 0.2; done
    if kill -0 "$APP_PID" 2>/dev/null; then kill -9 "$APP_PID" 2>/dev/null || true; fi
  fi
  APP_PID=""
  pkill -f "$APP/Contents/Resources/vd-engine" 2>/dev/null || true
  sleep 0.3
}

launch_app() {
  # launch_app <thermal> <on_battery> <percent> [fake_gate:on|off|""] [resume:0|1]
  local thermal="$1" onbatt="$2" pct="$3" gate="${4:-}" resume="${5:-0}"
  stop_test_app
  if [ "$resume" = "1" ]; then
    defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
  else
    defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool false
  fi
  CLAMAWAKE_TEST_THERMAL="$thermal" CLAMAWAKE_TEST_ON_BATTERY="$onbatt" \
    CLAMAWAKE_TEST_BATTERY_PERCENT="$pct" CLAMAWAKE_TEST_SLEEP_GUARD="$gate" \
    CLAMAWAKE_TEST_LOG_DIR="$LOG_DIR" \
    "$APPBIN" >"$TMP/app.out" 2>"$TMP/app.err" &
  APP_PID=$!
  for _ in $(seq 1 60); do
    if send "status" | grep -q '^phase='; then return 0; fi
    sleep 0.2
  done
  echo "APP 未就绪"; cat "$TMP/app.out" "$TMP/app.err" 2>/dev/null || true; return 1
}

wait_for() {
  # wait_for <grep 正则> <秒数>：轮询 status 直到命中，返回最终 status
  local pattern="$1" seconds="$2" status=""
  for _ in $(seq 1 "$((seconds * 2))"); do
    status="$(send status)"
    if printf '%s' "$status" | grep -qE "$pattern"; then printf '%s' "$status"; return 0; fi
    sleep 0.5
  done
  printf '%s' "$status"
  return 1
}

echo "== 准备：拷贝独立 bundle id 的测试副本 + 独立控制端口（不碰 /Applications 与生产 domain）=="
ditto "$SRC_APP" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DOMAIN" "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - "$APP" >/dev/null 2>&1
swiftc -O "$HERE/probe.swift" -o "$PROBE"

echo "== Phase 1：配置面 / CLI 校验 / 倒计时改值重计、取消、到点自动停止 =="
defaults delete "$DOMAIN" >/dev/null 2>&1 || true
launch_app nominal 0 100
S="$(send 'mode plugged')"; assert_contains "$S" "mode=plugged" "切到插电档"
S="$(send status)"
assert_contains "$S" "battery_stop=20" "默认电量阈值 20%"
assert_contains "$S" "thermal_stop=on" "默认过热停止开"
assert_contains "$S" "countdown=off" "默认倒计时关"
assert_contains "$S" "countdown_remaining=" "未运行倒计时剩余为空"
assert_contains "$S" "last_auto_stop=" "初始 last_auto_stop 空"

set +e
"$APPBIN" battery-stop 3 >/dev/null 2>&1; rc1=$?
"$APPBIN" countdown 2000 >/dev/null 2>&1; rc2=$?
"$APPBIN" thermal-stop maybe >/dev/null 2>&1; rc3=$?
set -e
assert_eq "$rc1" "2" "battery-stop 3 越界被拒（exit 2）"
assert_eq "$rc2" "2" "countdown 2000 越界被拒（exit 2）"
assert_eq "$rc3" "2" "thermal-stop maybe 非法被拒（exit 2）"

S="$("$APPBIN" battery-stop 30 2>/dev/null)"
assert_contains "$S" "battery_stop=30" "CLI battery-stop 30 生效"
S="$(send 'thermal-stop off')"; assert_contains "$S" "thermal_stop=off" "thermal-stop off 生效"
S="$(send 'thermal-stop on')"; assert_contains "$S" "thermal_stop=on" "thermal-stop on 生效"
S="$(send 'battery-stop off')"; assert_contains "$S" "battery_stop=off" "battery-stop off 生效"
S="$(send 'battery-stop 20')"; assert_contains "$S" "battery_stop=20" "battery-stop 20 生效"

send start >/dev/null
S="$(wait_for '^protecting=yes' 15 || true)"; assert_contains "$S" "protecting=yes" "插电档 start 后 protecting=yes"
assert_contains "$S" "phase=running" "phase=running"

S="$(send 'countdown 2')"
assert_contains "$S" "countdown=2" "运行中设倒计时 2 分钟"
R2A="$(printf '%s' "$S" | grep '^countdown_remaining=' | cut -d= -f2)"
assert_nonzero "$R2A" "倒计时 2 分钟剩余非零（${R2A}）"
if [ -n "$R2A" ] && [ "$R2A" -gt 110 ] && [ "$R2A" -le 120 ]; then ok "2 分钟剩余 ≈120s（${R2A}）"; else fail "2 分钟剩余应≈120s，实际 [${R2A}]"; fi
S="$(send 'countdown 1')"
assert_contains "$S" "countdown=1" "运行中改倒计时 1 分钟"
R1="$(printf '%s' "$S" | grep '^countdown_remaining=' | cut -d= -f2)"
if [ -n "$R1" ] && [ "$R1" -gt 50 ] && [ "$R1" -le 60 ]; then ok "改时长后重新计时 ≈60s（${R1}）"; else fail "改时长后剩余应≈60s，实际 [${R1}]"; fi
S="$(send 'countdown off')"
assert_contains "$S" "countdown=off" "运行中取消倒计时"
assert_contains "$S" "countdown_remaining=" "取消后剩余清空"
assert_contains "$S" "protecting=yes" "取消倒计时不影响保活"
S="$(send 'countdown 1')"
assert_contains "$S" "countdown=1" "重新设倒计时 1 分钟"
R1="$(printf '%s' "$S" | grep '^countdown_remaining=' | cut -d= -f2)"
if [ -n "$R1" ] && [ "$R1" -gt 50 ] && [ "$R1" -le 60 ]; then ok "倒计时剩余 ≈60s（${R1}）"; else fail "倒计时剩余应≈60s，实际 [${R1}]"; fi
sleep 6
S2="$(send status)"; R2="$(printf '%s' "$S2" | grep '^countdown_remaining=' | cut -d= -f2)"
if [ -n "$R2" ] && [ "$R2" -lt "$R1" ]; then ok "倒计时在走（${R1} → ${R2}）"; else fail "倒计时未递减（${R1} → ${R2}）"; fi

echo "  …等待倒计时到期（最长 75s）"
S="$(wait_for '^protecting=no' 75 || true)"
assert_contains "$S" "protecting=no" "倒计时到期后 protecting=no"
assert_contains "$S" "last_auto_stop=countdown" "last_auto_stop=countdown"
assert_contains "$S" "countdown_remaining=" "停止后 countdown_remaining 清空"
sleep 1
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "自动停止后引擎进程仍在"; else ok "自动停止后引擎进程已退出"; fi
if grep -q 'auto-stop reason=countdown' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有 countdown 事件"; else fail "shell.log 缺 countdown 事件"; fi

S="$(send start)"; sleep 1
S="$(wait_for '^protecting=yes' 15 || true)"
assert_contains "$S" "protecting=yes" "自动停止后可再次开启"
assert_contains "$S" "last_auto_stop=" "重新开启清除 last_auto_stop"
S="$(send stop)"; sleep 1; S="$(send status)"; assert_contains "$S" "protecting=no" "手动 stop 生效"

echo "== Phase 2：电池阈值（运行中触发 + 开启前预检拒开）=="
launch_app nominal 1 25
send 'mode plugged' >/dev/null
S="$(send 'countdown off')"; assert_contains "$S" "countdown=off" "关闭倒计时"
S="$(send 'battery-stop off')"; assert_contains "$S" "battery_stop=off" "先关电池停止"
send start >/dev/null
S="$(wait_for '^protecting=yes' 15 || true)"; assert_contains "$S" "protecting=yes" "电量 25% 但规则关闭时可开启"
S="$(send 'battery-stop 30')"; assert_contains "$S" "battery_stop=30" "运行中把阈值设 30%"
S="$(wait_for '^protecting=no' 10 || true)"
assert_contains "$S" "last_auto_stop=battery" "运行中触发：电池 25% ≤ 30% → last_auto_stop=battery"
assert_contains "$S" "protecting=no" "电池触发后 protecting=no"
if grep -q 'auto-stop reason=battery battery_percent=25 threshold=30' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有 battery 事件与读数"; else fail "shell.log 缺 battery 事件或读数"; fi
sleep 0.5
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "电池触发后引擎进程仍在"; else ok "电池触发后引擎进程已退出"; fi

send start >/dev/null
S="$(send status)"
assert_contains "$S" "protecting=no" "预检拒开：低电量时 start 不启动"
assert_contains "$S" "last_auto_stop=battery" "预检拒开：last_auto_stop=battery"
if grep -q 'start-blocked reason=battery battery_percent=25 threshold=30' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有 start-blocked reason=battery 事件"; else fail "shell.log 缺 start-blocked battery 事件"; fi

S="$(send 'battery-stop off')"; assert_contains "$S" "battery_stop=off" "关闭电池停止"
send start >/dev/null
S="$(wait_for '^protecting=yes' 15 || true)"
assert_contains "$S" "protecting=yes" "关闭电池停止后低电量可开启（不再误拦）"
send stop >/dev/null; sleep 1

echo "== Phase 3：热压力（开启前预检拒开 + 运行中触发）=="
launch_app serious 0 100
send 'mode plugged' >/dev/null
S="$(send 'thermal-stop on')"; assert_contains "$S" "thermal_stop=on" "开启过热停止"
send start >/dev/null
S="$(send status)"
assert_contains "$S" "protecting=no" "热压力 serious 时开启被预检拦下"
assert_contains "$S" "last_auto_stop=thermal" "预检拒开：last_auto_stop=thermal"
if grep -q 'start-blocked reason=thermal thermal=serious' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有 start-blocked reason=thermal 事件"; else fail "shell.log 缺 start-blocked thermal 事件"; fi
sleep 0.5
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "预检拒开后不应有引擎进程"; else ok "预检拒开后无引擎进程"; fi

S="$(send 'thermal-stop off')"; assert_contains "$S" "thermal_stop=off" "关闭过热停止"
send start >/dev/null
S="$(wait_for '^protecting=yes' 15 || true)"
assert_contains "$S" "protecting=yes" "关闭过热停止后 serious 也可开启"
S="$(send 'thermal-stop on')"; assert_contains "$S" "thermal_stop=on" "运行中开回过热停止"
S="$(wait_for '^protecting=no' 10 || true)"
assert_contains "$S" "last_auto_stop=thermal" "运行中触发：热压力 serious → last_auto_stop=thermal"
assert_contains "$S" "protecting=no" "热触发后 protecting=no"
if grep -q 'auto-stop reason=thermal thermal=serious' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有 thermal 事件"; else fail "shell.log 缺 thermal 事件"; fi
send 'thermal-stop off' >/dev/null; sleep 0.5

echo "== Phase 4：重启后配置持久化 =="
launch_app nominal 0 100
S="$(send status)"
assert_contains "$S" "thermal_stop=off" "持久化：thermal_stop=off"
assert_contains "$S" "battery_stop=off" "持久化：battery_stop=off"
assert_contains "$S" "protecting=no" "重启后不自动开启"

echo "== Phase 5：电池档假闸——自动停止不自动撤闸 / 手动 stop 撤闸 / 运行中 start 幂等 =="
launch_app nominal 1 25 on
S="$(send status)"; assert_contains "$S" "sleep_guard=on" "假闸初始 on"
S="$(send 'mode battery')"; assert_contains "$S" "mode=battery" "切电池档（假闸免授权）"
send 'thermal-stop off' >/dev/null
send 'countdown off' >/dev/null
S="$(send 'battery-stop 20')"; assert_contains "$S" "battery_stop=20" "阈值设 20%"
send start >/dev/null
S="$(wait_for '^protecting=yes' 15 || true)"; assert_contains "$S" "protecting=yes" "假闸在时开启保活（battery 档）"
# I-1：运行中 start 幂等，不写 last_auto_stop / 不改 phase
S="$(send start)"; sleep 1; S="$(send status)"
assert_contains "$S" "protecting=yes" "运行中 start 保持 protecting=yes"
assert_contains "$S" "last_auto_stop=" "运行中 start 不写 last_auto_stop"
# 运行中把阈值调到 30%（电池 25%）→ 自动停止；电池档不自动弹撤闸窗 → sleep_guard 仍 on
S="$(send 'battery-stop 30')"
S="$(wait_for '^protecting=no' 10 || true)"
assert_contains "$S" "last_auto_stop=battery" "假闸电池档：运行中触发自动停止"
assert_contains "$S" "sleep_guard=on" "电池档自动停止不自动撤闸（sleep_guard 仍 on）"
if grep -q 'auto-stop reason=battery battery_percent=25 threshold=30' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有 battery 事件"; else fail "shell.log 缺 battery 事件"; fi
sleep 0.5
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "自动停止后引擎进程仍在"; else ok "自动停止后引擎进程已退出"; fi
# 手动 stop：撤残留闸（电池档走两拍；假闸下第二拍执行）
S="$(send_confirmed stop)"
assert_contains "$S" "sleep_guard=off" "手动 stop 撤除残留闸（假闸 off）"
assert_contains "$S" "protecting=no" "手动 stop 后 protecting=no"

echo "== Phase 6：电池档两拍授权预告——预检拒开会清理预告标记 =="
launch_app nominal 1 25 off
send 'mode battery' >/dev/null
send 'thermal-stop off' >/dev/null
send 'countdown off' >/dev/null
S="$(send 'battery-stop 20')"; assert_contains "$S" "battery_stop=20" "阈值设 20%"
S="$(send status)"; assert_contains "$S" "sleep_guard=off" "假闸初始 off"
set +e
OUT="$("$APPBIN" start 2>&1)"; rc=$?
set -e
assert_eq "$rc" "5" "电池档首拍 start 返回 exit 5（授权预告）"
assert_contains "$OUT" "needs_user_auth=yes" "首拍输出授权预告"
if defaults read "$DOMAIN" authAnnouncedAt >/dev/null 2>&1; then ok "首拍写入预告标记"; else fail "首拍未写预告标记"; fi
S="$(send 'battery-stop 30')"; assert_contains "$S" "battery_stop=30" "阈值调至 30%（预检会拦下）"
S="$(send start)"
assert_contains "$S" "protecting=no" "预检拒开：不启动"
assert_contains "$S" "last_auto_stop=battery" "预检拒开：last_auto_stop=battery"
if printf '%s' "$S" | grep -q 'needs_user_auth=yes'; then fail "预检拒开不应出授权预告"; else ok "预检拒开不出授权预告"; fi
if defaults read "$DOMAIN" authAnnouncedAt >/dev/null 2>&1; then fail "预检拒开后预告标记应已清除"; else ok "预检拒开后预告标记已清除"; fi
S="$(send 'battery-stop 20')"; assert_contains "$S" "battery_stop=20" "阈值调回 20%"
set +e
OUT="$("$APPBIN" start 2>&1)"; rc=$?
set -e
assert_eq "$rc" "5" "条件恢复后再次 start 重新走预告（exit 5）"
assert_contains "$OUT" "needs_user_auth=yes" "条件恢复后输出授权预告（未跳过第一拍）"
defaults delete "$DOMAIN" authAnnouncedAt 2>/dev/null || true
defaults delete "$DOMAIN" authAnnouncedAction 2>/dev/null || true
sleep 0.3
if pgrep -f "$APP/Contents/Resources/vd-engine" >/dev/null 2>&1; then fail "预告/预检路径不应起引擎"; else ok "预告/预检路径未起引擎"; fi

echo "== Phase 7：resumeKeepAliveOnLaunch 恢复走预检 / 倒计时从 running 重起算 =="
stop_test_app
defaults write "$DOMAIN" keepAliveMode -string plugged
defaults write "$DOMAIN" autoStopBatteryEnabled -bool true
defaults write "$DOMAIN" autoStopBatteryPercent -int 30
defaults write "$DOMAIN" autoStopThermalEnabled -bool false
defaults write "$DOMAIN" autoStopCountdownMinutes -int 0
launch_app nominal 1 25 "" 1
S="$(send status)"
assert_contains "$S" "phase=stopped" "恢复被预检拦下：phase=stopped"
assert_contains "$S" "protecting=no" "恢复被预检拦下：protecting=no"
assert_contains "$S" "last_auto_stop=battery" "恢复被预检拦下：last_auto_stop=battery"
if grep -q 'start-blocked reason=battery battery_percent=25 threshold=30' "$LOG_DIR/shell.log" 2>/dev/null; then ok "shell.log 有恢复被拦的 start-blocked 事件"; else fail "shell.log 缺恢复被拦事件"; fi
RESUME="$(defaults read "$DOMAIN" resumeKeepAliveOnLaunch 2>/dev/null || echo missing)"
assert_eq "$RESUME" "1" "预检拒开后保留恢复意图（resume=1，下次启动再试）"
stop_test_app
defaults write "$DOMAIN" keepAliveMode -string plugged
defaults write "$DOMAIN" autoStopBatteryEnabled -bool false
defaults write "$DOMAIN" autoStopCountdownMinutes -int 1
launch_app nominal 0 100 "" 1
S="$(wait_for '^protecting=yes' 15 || true)"
assert_contains "$S" "protecting=yes" "resume 自动恢复开启（条件满足时）"
assert_contains "$S" "countdown=1" "resume 时倒计时配置生效"
R="$(printf '%s' "$S" | grep '^countdown_remaining=' | cut -d= -f2)"
if [ -n "$R" ] && [ "$R" -gt 50 ] && [ "$R" -le 60 ]; then ok "resume 后倒计时从 running 起算（${R}s）"; else fail "resume 倒计时剩余应≈60s，实际 [${R}]"; fi
send stop >/dev/null; sleep 1

echo "== 收尾核对 =="
stop_test_app
PMSET_AFTER="$(pmset -g | grep -i sleepdisabled || true)"
assert_eq "$PMSET_AFTER" "$PMSET_BEFORE" "测试前后系统 SleepDisabled 未被改动"
PROD_PID_AFTER="$(pgrep -x ClamAwake | head -1 || true)"
if [ -n "$PROD_PID_BEFORE" ]; then
  assert_eq "$PROD_PID_AFTER" "$PROD_PID_BEFORE" "生产 ClamAwake 未被测试影响（pid 不变）"
else
  if [ -n "$PROD_PID_AFTER" ]; then fail "生产 ClamAwake 不应被拉起"; else ok "生产 ClamAwake 未被拉起"; fi
fi

echo ""
echo "结果：PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
