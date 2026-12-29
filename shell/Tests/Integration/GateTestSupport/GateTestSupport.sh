# shellcheck shell=bash
# ClamAwake 开关免密 B — 集成测试共用装置（被 gate-service-e2e.sh / 其他集成脚本 source）
# GPL-3.0，见仓库 LICENSE
#
# 只做：断言计数、CDHash 读取、测试 pin/state 写读、假闸文件写读、生产环境快照/比对。
# 所有路径由调用方给出的临时目录决定；本库不碰 /Applications、/Library、真实 pmset 写。

PASS=0
FAIL=0
FAIL_LINES=()

ok() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_LINES+=("$1"); echo "  FAIL: $1"; }

section() { echo; echo "== $* =="; }
note() { echo "  · $*"; }

assert_eq() {
    if [ "$1" = "$2" ]; then ok "$3"; else fail "$3（期望 [$2]，实际 [$1]）"; fi
}

assert_ne() {
    if [ "$1" != "$2" ]; then ok "$3"; else fail "$3（不应等于 [$2]）"; fi
}

assert_contains() {
    local hay="$1" needle="$2" label="$3"
    if printf '%s' "$hay" | grep -qF -- "$needle"; then
        ok "$label"
    else
        fail "${label}（缺 [$needle]；实际：$(printf '%s' "$hay" | tr '\n' ' ' | cut -c1-500)）"
    fi
}

assert_not_contains() {
    local hay="$1" needle="$2" label="$3"
    if printf '%s' "$hay" | grep -qF -- "$needle"; then
        fail "${label}（不应含 [$needle]；实际：$(printf '%s' "$hay" | tr '\n' ' ' | cut -c1-500)）"
    else
        ok "$label"
    fi
}

assert_match() {
    local hay="$1" pattern="$2" label="$3"
    if printf '%s' "$hay" | grep -qE -- "$pattern"; then ok "$label"; else fail "${label}（不匹配 /$pattern/；实际：$(printf '%s' "$hay" | tr '\n' ' ' | cut -c1-500)）"; fi
}

assert_file_contains() {
    local file="$1" needle="$2" label="$3"
    if [ -f "$file" ] && grep -qF -- "$needle" "$file"; then
        ok "$label"
    else
        fail "${label}（$file 缺 [$needle]）"
    fi
}

assert_file_not_contains() {
    local file="$1" needle="$2" label="$3"
    if [ -f "$file" ] && grep -qF -- "$needle" "$file"; then
        fail "${label}（$file 不应含 [$needle]）"
    else
        ok "$label"
    fi
}

assert_exists() { if [ -e "$1" ]; then ok "$2"; else fail "$2（不存在：$1）"; fi; }
assert_not_exists() { if [ -e "$1" ]; then fail "$2（不应存在：$1）"; else ok "$2"; fi; }
assert_not_dir() { if [ -d "$1" ]; then fail "$2（不应存在目录：$1）"; else ok "$2"; fi; }

# 读取已签名二进制/App 的 CDHash（arm64 切片，40 位小写 hex）
cdhash_of() {
    /usr/bin/codesign --display --verbose=4 --arch arm64 "$1" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p' | head -n 1
}

# 读测试 state.plist 的布尔字段（true/false/missing）
state_bool() {
    local key="$1" state_file="${STATE_DIR}/state.plist"
    if [ ! -f "$state_file" ]; then echo missing; return 0; fi
    /usr/libexec/PlistBuddy -c "Print :${key}" "$state_file" 2>/dev/null || echo missing
}

# 写测试 state.plist（先临时文件再 mv，模拟原子写；字段：gate_owned / desired）
write_state() {
    local owned="$1" desired="$2" tmp="${STATE_DIR}/state.plist.tmp.$$"
    mkdir -p "$STATE_DIR"
    cat > "$tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>gate_owned</key><$([ "$owned" = true ] && echo true || echo false)/>
<key>desired</key><$([ "$desired" = true ] && echo true || echo false)/>
</dict></plist>
PLIST
    mv "$tmp" "$STATE_DIR/state.plist"
}

# 写测试 pin.plist（client_identifier/client_cdhash/daemon_*）
write_pin() {
    local pin_path="$1" client_id="$2" client_cd="$3" daemon_cd="$4" daemon_id="${5:-com.clamawake.gate}" proto="${6:-1}" tmp="${1}.tmp.$$"
    cat > "$tmp" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>protocol_version</key><integer>${proto}</integer>
<key>client_identifier</key><string>${client_id}</string>
<key>client_cdhash</key><string>${client_cd}</string>
<key>client_version</key><string>0.4.0</string>
<key>daemon_identifier</key><string>${daemon_id}</string>
<key>daemon_cdhash</key><string>${daemon_cd}</string>
<key>daemon_version</key><string>0.4.0</string>
<key>install_mode</key><string>e2e</string>
</dict></plist>
PLIST
    mv "$tmp" "$pin_path"
}

# 假闸文件（测试 host 与测试 App 共用）读写
gate_value() { tr -d '[:space:]' < "$GATE_FILE" 2>/dev/null || echo missing; }
set_gate() { printf '%s\n' "$1" > "$GATE_FILE"; }

wait_gate_value() { # <expected> <seconds>
    local expected="$1" seconds="$2" i
    for i in $(seq 1 $((seconds * 10))); do
        [ "$(gate_value)" = "$expected" ] && return 0
        sleep 0.1
    done
    return 1
}

wait_state_bool() { # <key> <expected> <seconds>
    local key="$1" expected="$2" seconds="$3" i val
    for i in $(seq 1 $((seconds * 10))); do
        val="$(state_bool "$key")"
        [ "$val" = "$expected" ] && return 0
        sleep 0.1
    done
    return 1
}

# 等待日志文件出现某模式（-F 固串；-E 正则）
wait_file_contains() { # <file> <needle> <seconds>
    local file="$1" needle="$2" seconds="$3" i
    for i in $(seq 1 $((seconds * 10))); do
        if [ -f "$file" ] && grep -qF -- "$needle" "$file" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

wait_file_match() {
    local file="$1" pattern="$2" seconds="$3" i
    for i in $(seq 1 $((seconds * 10))); do
        if [ -f "$file" ] && grep -qE -- "$pattern" "$file" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    return 1
}

# 生产环境快照（只读）
snapshot_production() {
    PROD_PMSET_BEFORE="$(/usr/bin/pmset -g 2>/dev/null | grep -i sleepdisabled || true)"
    PROD_APP_PID_BEFORE="$(pgrep -x ClamAwake | sort -n | tr '\n' ' ' | sed 's/ $//' || true)"
    PROD_ENGINE_PID_BEFORE="$(pgrep -f '/Applications/ClamAwake.app/Contents/Resources/vd-engine' | sort -n | tr '\n' ' ' | sed 's/ $//' || true)"
    PROD_APP_MTIME_BEFORE="$(stat -f '%m' /Applications/ClamAwake.app 2>/dev/null || echo missing)"
    PROD_APP_HASH_BEFORE="$(find /Applications/ClamAwake.app -type f 2>/dev/null | sort | xargs /usr/bin/shasum -a 256 2>/dev/null | /usr/bin/shasum -a 256 | awk '{print $1}')"
    PROD_SYSTEM_JOB_BEFORE="$(/bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1 && echo loaded || echo absent)"
    PROD_LIB_BEFORE="$(find '/Library/LaunchDaemons' '/Library/PrivilegedHelperTools' '/Library/Application Support' '/Library/Logs' -maxdepth 2 -iname '*clamawake*' 2>/dev/null | sort || true)"
}

# 读取当前生产环境读数（用于收尾比对）；结果放 PROD_*_AFTER
read_production_after() {
    PROD_PMSET_AFTER="$(/usr/bin/pmset -g 2>/dev/null | grep -i sleepdisabled || true)"
    PROD_APP_PID_AFTER="$(pgrep -x ClamAwake | sort -n | tr '\n' ' ' | sed 's/ $//' || true)"
    PROD_ENGINE_PID_AFTER="$(pgrep -f '/Applications/ClamAwake.app/Contents/Resources/vd-engine' | sort -n | tr '\n' ' ' | sed 's/ $//' || true)"
    PROD_APP_MTIME_AFTER="$(stat -f '%m' /Applications/ClamAwake.app 2>/dev/null || echo missing)"
    PROD_APP_HASH_AFTER="$(find /Applications/ClamAwake.app -type f 2>/dev/null | sort | xargs /usr/bin/shasum -a 256 2>/dev/null | /usr/bin/shasum -a 256 | awk '{print $1}')"
    PROD_SYSTEM_JOB_AFTER="$(/bin/launchctl print system/com.clamawake.gate >/dev/null 2>&1 && echo loaded || echo absent)"
    PROD_LIB_AFTER="$(find '/Library/LaunchDaemons' '/Library/PrivilegedHelperTools' '/Library/Application Support' '/Library/Logs' -maxdepth 2 -iname '*clamawake*' 2>/dev/null | sort || true)"
}