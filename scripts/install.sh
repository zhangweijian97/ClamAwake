#!/bin/sh
# ClamAwake 安装/卸载脚本（0.4.0；开关免密 B）
#
# 用法：sh install.sh [--uninstall] [本地DMG路径]
#   - 无参数：下载 GitHub Release latest 的 ClamAwake.dmg 并安装/升级（两拍管理员授权）；
#   - 本地 DMG 路径：离线安装/升级；
#   - --uninstall：卸载掌闸服务（两拍管理员授权；不取包）。
#
# 安全模型与行为（评审 I-2 / I-3 / I-4 / M-4）：
#   - 本脚本不以 App 的 CFMessagePort status 文本作为任何 root 决策依据（同用户可伪造）。
#   - root 事务自行读取旧 root state（/Library/Application Support/ClamAwakeGate/state.plist）与实际 pmset：
#       * 撤闸：实际 SleepDisabled=1 或旧 state.gate_owned=true（含 state 损坏→owned）→ 先 pmset 0；
#         安装/升级/卸载都会清掉残留的禁睡闸（SleepDisabled 置 0）。
#       * 自动恢复授权 resume_desired=1：仅当旧 root state 有效且 desired=true 且 gate_owned=true
#         （此前已授权且仍由旧掌闸服务持有的保护）；旧 0.3.11 无 state（首次升级）、残留闸、仅 plugged、
#         App 未运行/仅断开残留 desired → 0（不自动恢复，需装完后手动开启：菜单，或 CLI 两拍 + 确认窗）。
#   - root 成功输出 gate_install=ok … resume_desired=0|1；本脚本只据此决定是否写本地 resumeKeepAliveOnLaunch：
#       resume_desired=1 → 写 true、open、轮询恢复 battery 终态（protecting=yes/sleep_guard=on/gate_lease=held/gate_desired=yes）；
#       resume_desired=0 → 删除本地 resume 键（不自动恢复保护）、open、等控制端口就绪并打印 status。
#   - 换装会停止当前保活（旧 App 被 root 事务停止）；两拍 prompt_text 明示上述恢复条件、手动开启方式与残留闸清理。
#   - --uninstall 固定内联 root 命令（不再执行用户可写 App 内的 gate-service.sh）：先 pmset 0、停 App、bootout、
#     删 plist/daemon/pin+state/log，并在 root 侧与本脚本两侧核对关键路径已删除（失败返回非零）；
#     pin/plist/daemon/ClamAwakeGate 目录或日志目录任一残留都按已安装处理（不报 not_installed）。
#   - App 停止由 root 事务按可执行路径锚定匹配（^/Applications/ClamAwake[.]app/Contents/MacOS/ClamAwake）完成；
#     本脚本不按进程名 pgrep，也不读取旧 status 文本。
#
# 退出码：0 成功；1 一般失败；2 用法错误；4 管理员授权被取消/失败（未改动）；5 两拍预告。
#
# 测试接缝（仅 gate-install-test.sh 使用，生产不要设置）：
#   CLAWAKE_INSTALL_APP   已安装 App 路径（默认 /Applications/ClamAwake.app）
#   CLAWAKE_SYSTEM_ROOT   把 /Library 查重（pin/plist/daemon/支持与日志目录）映射到测试根目录（默认空=真实 /Library）
set -e

DMG_URL="https://github.com/zhangweijian97/ClamAwake/releases/latest/download/ClamAwake.dmg"
APP=$CLAWAKE_INSTALL_APP
if [ -z "$APP" ]; then APP="/Applications/ClamAwake.app"; fi
BIN="$APP/Contents/MacOS/ClamAwake"
SYS=$CLAWAKE_SYSTEM_ROOT
HELPER_BIN="$SYS/Library/PrivilegedHelperTools/com.clamawake.gate"
PLIST_PATH="$SYS/Library/LaunchDaemons/com.clamawake.gate.plist"
SUPPORT_DIR="$SYS/Library/Application Support/ClamAwakeGate"
PIN_PATH="$SUPPORT_DIR/pin.plist"
LOG_DIR="$SYS/Library/Logs/ClamAwakeGate"
DOMAIN="com.clamawake.app"
TMPBASE=$TMPDIR
if [ -z "$TMPBASE" ]; then TMPBASE=/tmp; fi

MODE="install"
DMG_ARG=""
TMP=""
MOUNT_DIR=""
MOUNTED=0
AUTH_OUT_FILE=""
AUTH_ERR_FILE=""
ROOT_OUT=""
ROOT_ERR=""
RESUME_DESIRED=0
STATUS=""

usage() {
  cat <<'USAGE'
用法：sh install.sh [--uninstall] [本地DMG路径]
  无参数            下载 latest ClamAwake.dmg 并安装/升级（两拍管理员授权）
  <本地DMG路径>     用本地 DMG 安装/升级
  --uninstall       卸载掌闸服务（两拍管理员授权；先撤闸并停止 ClamAwake）
安装/升级行为：
  · 管理员授权一次：安装/更新掌闸服务并锁定当前版本；换装会停止当前保活（旧 App 被停止）。
  · 自动恢复保护仅限：旧 root state 有效且 desired=true 且 gate_owned=true（此前已授权且仍由旧掌闸服务持有的保护）。
  · 旧 0.3.11 首次升级或其他情形（仅插电保活、残留闸、App 未运行等）不自动恢复；装完后需手动开启：菜单，或 CLI 两拍 + 确认窗。
  · 安装/升级会清除残留的禁睡闸（SleepDisabled 置 0）；完成后打印 status 与 readme。
退出码：0 成功；1 一般失败；2 用法错误；4 管理员授权被取消/失败；5 两拍预告
USAGE
}

cleanup() {
  if [ "$MOUNTED" = "1" ] && [ -n "$MOUNT_DIR" ]; then
    hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || true
    MOUNTED=0
  fi
  if [ -n "$TMP" ] && [ -d "$TMP" ]; then
    rm -rf "$TMP" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# ---------- 参数 ----------
while [ $# -gt 0 ]; do
  case "$1" in
    --uninstall) MODE="uninstall"; shift ;;
    -h|--help) usage; exit 0 ;;
    --*) echo "错误：未知参数 $1" >&2; usage >&2; exit 2 ;;
    *)
      if [ -n "$DMG_ARG" ]; then echo "错误：只能指定一个 DMG 路径" >&2; usage >&2; exit 2; fi
      DMG_ARG="$1"; shift ;;
  esac
done
if [ "$MODE" = "uninstall" ] && [ -n "$DMG_ARG" ]; then
  echo "错误：--uninstall 不接受 DMG 参数" >&2; usage >&2; exit 2
fi

# ---------- 两拍标记（与 App 共用 UserDefaults domain；5 分钟窗口、精确 action） ----------
auth_announced_recently() {
  want="$1"
  at=$(defaults read "$DOMAIN" authAnnouncedAt 2>/dev/null || echo 0)
  case "$at" in ''|*[!0-9.]*) return 1 ;; esac
  act=$(defaults read "$DOMAIN" authAnnouncedAction 2>/dev/null || true)
  [ "$act" = "$want" ] || return 1
  awk -v a="$at" -v n="$(date +%s)" 'BEGIN { d = n - a; exit !(d >= 0 && d <= 300) }'
}

write_auth_marker() {
  defaults write "$DOMAIN" authAnnouncedAt -int "$(date +%s)"
  defaults write "$DOMAIN" authAnnouncedAction -string "$1"
}

consume_auth_marker() {
  defaults delete "$DOMAIN" authAnnouncedAt 2>/dev/null || true
  defaults delete "$DOMAIN" authAnnouncedAction 2>/dev/null || true
}

# ---------- 引号/转义 ----------
# /bin/sh 单引号字面量：内部单引号写成 '\''
sh_squote() {
  printf "'"
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
  printf "'"
}

# AppleScript 字符串字面量转义：反斜杠与双引号
as_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

run_privileged() {
  # run_privileged <prompt> <shell-command>；成功设置 ROOT_OUT，失败设置 ROOT_ERR
  rp_prompt="$1"
  rp_cmd="$2"
  rp_script="do shell script \"$(as_escape "$rp_cmd")\" with administrator privileges with prompt \"$(as_escape "$rp_prompt")\""
  ROOT_OUT=""
  ROOT_ERR=""
  if osascript -e "$rp_script" >"$AUTH_OUT_FILE" 2>"$AUTH_ERR_FILE"; then
    ROOT_OUT=$(cat "$AUTH_OUT_FILE" 2>/dev/null || true)
    return 0
  fi
  ROOT_ERR=$(cat "$AUTH_ERR_FILE" 2>/dev/null || true)
  return 1
}

auth_failure_is_cancel() {
  case "$1" in
    *-128*|*-60005*|*-60006*|*"User canceled"*|*"User cancelled"*|*"user canceled"*) return 0 ;;
  esac
  return 1
}

install_failed_msg() {
  printf '%s\n' "$1" >&2
  printf '%s\n' "安装未完成：系统睡眠已恢复默认；请重跑本脚本（幂等）" >&2
}

# ---------- 恢复轮询（仅当 root 输出 resume_desired=1 时；固定 battery 终态） ----------
resume_settled() {
  rs_status="$1"
  case "$rs_status" in *phase=starting*) return 1 ;; esac
  case "$rs_status" in *gate_service=ready*) ;; *) return 1 ;; esac
  case "$rs_status" in *gate_pending=confirm*|*gate_pending=apply*) return 1 ;; esac
  case "$rs_status" in *protecting=yes*) ;; *) return 1 ;; esac
  case "$rs_status" in *sleep_guard=on*) ;; *) return 1 ;; esac
  case "$rs_status" in *gate_lease=held*) ;; *) return 1 ;; esac
  case "$rs_status" in *gate_desired=yes*) ;; *) return 1 ;; esac
  return 0
}

poll_resume() {
  pr_i=0
  while [ "$pr_i" -lt 24 ]; do
    STATUS=$("$BIN" status 2>/dev/null || true)
    if resume_settled "$STATUS"; then return 0; fi
    sleep 0.5
    pr_i=$((pr_i + 1))
  done
  STATUS=$("$BIN" status 2>/dev/null || true)
  resume_settled "$STATUS"
}

poll_port() {
  pp_i=0
  while [ "$pp_i" -lt 24 ]; do
    STATUS=$("$BIN" status 2>/dev/null || true)
    case "$STATUS" in *phase=*) return 0 ;; esac
    sleep 0.5
    pp_i=$((pp_i + 1))
  done
  STATUS=$("$BIN" status 2>/dev/null || true)
  case "$STATUS" in *phase=*) return 0 ;; esac
  return 1
}

# ---------- 安装/升级 ----------
do_install() {
  # 1. 取包
  TMP=$(mktemp -d "$TMPBASE/clamawake-install.XXXXXX") || { echo "错误：无法创建临时目录" >&2; exit 1; }
  AUTH_OUT_FILE="$TMP/root.out"
  AUTH_ERR_FILE="$TMP/root.err"
  if [ -n "$DMG_ARG" ]; then
    [ -f "$DMG_ARG" ] || { echo "错误：本地 DMG 不存在：$DMG_ARG"; exit 1; }
    case "$DMG_ARG" in /*) DMG="$DMG_ARG" ;; *) DMG="$PWD/$DMG_ARG" ;; esac
  else
    DMG="$TMP/ClamAwake.dmg"
    if ! curl -fsSL -o "$DMG" "$DMG_URL"; then
      echo "错误：下载 DMG 失败：$DMG_URL" >&2
      exit 1
    fi
  fi

  # 2. 两拍预告（首拍只写标记 + 输出；不挂载、不弹窗、不读取 App status）
  if ! auth_announced_recently install; then
    write_auth_marker install
    printf '%s\n' "needs_user_auth=yes"
    printf '%s\n' "prompt_text=即将弹出管理员授权窗：请先告知用户「输入管理员密码以完成安装（本次授权会安装/更新掌闸服务并锁定当前版本，之后电池档开关与退出免密；换装会停止当前保活；只有此前已授权且仍由旧掌闸服务持有的保护（旧 root state desired=true 且 gate_owned=true）才会自动恢复；旧 0.3.11 首次升级或其他情形不会自动恢复，装完后需手动开启：菜单，或 CLI 两拍 + 确认窗；安装/升级会同时清除残留的禁睡闸）」，用户准备好后重新执行本命令"
    exit 5
  fi
  consume_auth_marker

  # 3. 挂载 DMG + 一次管理员授权跑 root 事务（root 自读旧 state/实际 pmset；本脚本不传 status 派生参数）
  MOUNT_DIR="$TMP/mnt"
  mkdir -p "$MOUNT_DIR"
  if ! hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MOUNT_DIR" >/dev/null 2>&1; then
    echo "错误：挂载 DMG 失败：$DMG" >&2
    exit 1
  fi
  MOUNTED=1
  STAGED="$MOUNT_DIR/ClamAwake.app"
  GATE_SCRIPT="$STAGED/Contents/Resources/Gate/gate-service.sh"
  if [ ! -d "$STAGED" ] || [ ! -x "$GATE_SCRIPT" ]; then
    echo "错误：DMG 内缺少 ClamAwake.app 或可执行 gate-service.sh：$STAGED" >&2
    exit 1
  fi

  ROOT_CMD="$(sh_squote "$GATE_SCRIPT") replace --staged-app $(sh_squote "$STAGED") --target /Applications/ClamAwake.app"
  PROMPT="ClamAwake 需要管理员权限来安装掌闸服务（一次授权，之后开关免密）"
  if ! run_privileged "$PROMPT" "$ROOT_CMD"; then
    if auth_failure_is_cancel "$ROOT_ERR"; then
      printf '%s\n' "已取消：未安装掌闸服务，未改动现有安装"
      exit 4
    fi
    install_failed_msg "$ROOT_ERR"
    exit 1
  fi
  case "$ROOT_OUT" in
    *"gate_install=ok "*) ;;
    *) install_failed_msg "root 事务未返回成功回执：$ROOT_OUT"; exit 1 ;;
  esac
  # 只采信 root 输出决定本地 resume 键与是否等待自动恢复（评审 I-2）
  case "$ROOT_OUT" in
    *"resume_desired=1"*) RESUME_DESIRED=1 ;;
    *"resume_desired=0"*) RESUME_DESIRED=0 ;;
    *) install_failed_msg "root 事务未返回 resume_desired 字段：$ROOT_OUT"; exit 1 ;;
  esac
  printf '%s\n' "$ROOT_OUT"

  # 4. 卸载 DMG
  if [ "$MOUNTED" = "1" ]; then
    hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || true
    MOUNTED=0
  fi

  # 5. 拉起与恢复：只以 root 输出为准
  if [ "$RESUME_DESIRED" = "1" ]; then
    defaults write "$DOMAIN" resumeKeepAliveOnLaunch -bool true
    open -b "$DOMAIN" >/dev/null 2>&1 || true
    if ! poll_resume; then
      if [ -n "$STATUS" ]; then printf '%s\n' "$STATUS"; fi
      echo "错误：root 指示 resume_desired=1，但换装后保活未在 12s 内恢复（未满足 protecting=yes/sleep_guard=on/gate_lease=held/gate_desired=yes，见上方 status）" >&2
      exit 1
    fi
    printf '%s\n' "$STATUS"
    printf '%s\n' "安装完成：已自动恢复保护（旧 root state desired=true 且 gate_owned=true；resume_desired=1）。"
  else
    # root 未确认自动恢复授权：清掉本地 resume 提示键（不写 true、防伪造残留），只拉起并等控制端口
    defaults delete "$DOMAIN" resumeKeepAliveOnLaunch 2>/dev/null || true
    open -b "$DOMAIN" >/dev/null 2>&1 || true
    if ! poll_port; then
      if [ -n "$STATUS" ]; then printf '%s\n' "$STATUS"; fi
      echo "错误：ClamAwake 启动后控制端口未就绪（见上方 status）" >&2
      exit 1
    fi
    printf '%s\n' "$STATUS"
    printf '%s\n' "安装完成：未自动恢复保护（resume_desired=0；旧 0.3.11 首次升级、仅插电保活、残留闸或 App 未运行等情形不自动恢复）。如需电池档保活请手动开启：菜单点击，或 CLI 两拍 + 确认窗。安装/升级已清除残留的禁睡闸。"
  fi

  # 6. readme（agent 材料）
  if ! "$BIN" readme; then
    echo "readme 输出失败；agent 材料见 README「For AI agents」节：https://github.com/zhangweijian97/ClamAwake#for-ai-agents"
  fi
  exit 0
}

# ---------- 卸载 ----------
inline_uninstall_cmd() {
  # 固定内联 root 命令（评审 I-3：不再执行用户可写 App 内的 gate-service.sh）：
  # 先撤闸 → 按路径锚定停 App（quit → TERM → KILL）→ bootout 并等 print 消失 → 删四个落点
  # → 核对关键路径/launchd job/SleepDisabled=0/App 已停，任一不符 exit 1（评审 M-4）。
  cat <<'INLINE'
/usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true; U=$(/usr/bin/stat -f %u /dev/console 2>/dev/null || /usr/bin/id -u); APP_PAT='^/Applications/ClamAwake[.]app/Contents/MacOS/ClamAwake'; /bin/launchctl asuser "$U" /usr/bin/osascript -e 'quit app "ClamAwake"' >/dev/null 2>&1 || true; i=0; while /usr/bin/pgrep -f "$APP_PAT" >/dev/null 2>&1 && [ "$i" -lt 40 ]; do /bin/sleep 0.25; i=$((i+1)); done; if /usr/bin/pgrep -f "$APP_PAT" >/dev/null 2>&1; then /usr/bin/pkill -TERM -f "$APP_PAT" >/dev/null 2>&1 || true; fi; i=0; while /usr/bin/pgrep -f "$APP_PAT" >/dev/null 2>&1 && [ "$i" -lt 12 ]; do /bin/sleep 0.25; i=$((i+1)); done; if /usr/bin/pgrep -f "$APP_PAT" >/dev/null 2>&1; then /usr/bin/pkill -KILL -f "$APP_PAT" >/dev/null 2>&1 || true; fi; i=0; while /usr/bin/pgrep -f "$APP_PAT" >/dev/null 2>&1 && [ "$i" -lt 8 ]; do /bin/sleep 0.25; i=$((i+1)); done; /bin/launchctl bootout system/com.clamawake.gate >/dev/null 2>&1 || true; i=0; while /bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1 && [ "$i" -lt 40 ]; do /bin/sleep 0.25; i=$((i+1)); done; /bin/rm -f /Library/LaunchDaemons/com.clamawake.gate.plist /Library/PrivilegedHelperTools/com.clamawake.gate; /bin/rm -rf "/Library/Application Support/ClamAwakeGate" /Library/Logs/ClamAwakeGate; RC=0; for P in /Library/LaunchDaemons/com.clamawake.gate.plist /Library/PrivilegedHelperTools/com.clamawake.gate "/Library/Application Support/ClamAwakeGate" /Library/Logs/ClamAwakeGate; do if [ -e "$P" ]; then echo "uninstall-failed: leftover $P" >&2; RC=1; fi; done; if /bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1; then echo "uninstall-failed: job still loaded" >&2; RC=1; fi; V=$(/usr/bin/pmset -g 2>/dev/null | /usr/bin/awk '/SleepDisabled/ {print $2; exit}'); if [ "$V" != "0" ]; then echo "uninstall-failed: SleepDisabled=$V" >&2; RC=1; fi; if /usr/bin/pgrep -f "$APP_PAT" >/dev/null 2>&1; then echo "uninstall-failed: app still running" >&2; RC=1; fi; exit "$RC"
INLINE
}

do_uninstall() {
  # 1. 未检测到服务（含残留目录/日志）→ 不弹授权、不取包，直接成功
  if [ ! -e "$PIN_PATH" ] && [ ! -e "$PLIST_PATH" ] && [ ! -e "$HELPER_BIN" ] && [ ! -e "$SUPPORT_DIR" ] && [ ! -e "$LOG_DIR" ]; then
    printf '%s\n' "gate_service=not_installed"
    printf '%s\n' "未检测到掌闸服务（pin/plist/daemon/ClamAwakeGate 目录/日志目录均不存在），无需卸载。"
    exit 0
  fi

  TMP=$(mktemp -d "$TMPBASE/clamawake-uninstall.XXXXXX") || { echo "错误：无法创建临时目录" >&2; exit 1; }
  AUTH_OUT_FILE="$TMP/root.out"
  AUTH_ERR_FILE="$TMP/root.err"

  # 2. 两拍（action=uninstall）
  if ! auth_announced_recently uninstall; then
    write_auth_marker uninstall
    printf '%s\n' "needs_user_auth=yes"
    printf '%s\n' "prompt_text=即将弹出管理员授权窗：请先告知用户「输入管理员密码以卸载掌闸服务并恢复系统默认睡眠（之后电池档开关需要管理员密码；当前保活会停止）」，用户准备好后重新执行本命令"
    exit 5
  fi
  consume_auth_marker

  # 3. root 卸载：固定内联命令（不执行用户可写 App 脚本）
  ROOT_CMD=$(inline_uninstall_cmd)
  PROMPT="ClamAwake 需要管理员权限来卸载掌闸服务（之后电池档开关将需要管理员密码）"
  if ! run_privileged "$PROMPT" "$ROOT_CMD"; then
    if auth_failure_is_cancel "$ROOT_ERR"; then
      printf '%s\n' "已取消：未卸载掌闸服务，未改动现有安装"
      exit 4
    fi
    printf '%s\n' "$ROOT_ERR" >&2
    printf '%s\n' "卸载未完成：掌闸服务可能仍部分存在；请重跑本脚本（幂等）" >&2
    exit 1
  fi

  # 4. 本侧再核对关键路径确已删除（root 内联命令已核对；双保险）
  LEFT=0
  for p in "$PLIST_PATH" "$HELPER_BIN" "$SUPPORT_DIR" "$LOG_DIR"; do
    if [ -e "$p" ]; then
      printf '卸载后仍残留: %s\n' "$p" >&2
      LEFT=1
    fi
  done
  if [ "$LEFT" != "0" ]; then
    printf '%s\n' "卸载未完成：关键路径仍存在（请重跑本脚本，幂等）" >&2
    exit 1
  fi

  printf '%s\n' "gate_service=not_installed"
  printf '%s\n' "已卸载：电池档开关将回退为管理员密码授权；ClamAwake 已停止"
  exit 0
}

if [ "$MODE" = "uninstall" ]; then
  do_uninstall
else
  do_install
fi
