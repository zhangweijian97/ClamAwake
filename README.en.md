# ClamAwake — macOS Lid-Closed No-Sleep Tool

[简体中文](README.md) | **English**

<p align="center"><img src="assets/AppIcon-1024.png" width="140" alt="ClamAwake"></p>

With the lid closed, the machine keeps running AI tasks and long jobs — and the screen stays off.

> **For agents**: skip to [For AI agents](#for-ai-agents) — it is the executable path (install → decide → verify → clean up); you don't need the rest of this manual.

Docs: [Architecture](docs/ARCHITECTURE.md) · [Acceptance](docs/ACCEPTANCE.md) · [Distribution](docs/DISTRIBUTION.md) · [Maintenance](docs/MAINTENANCE.md) · [Security & vulnerability reporting](SECURITY.md)

## The problem

Close a MacBook's lid and macOS goes to sleep by default — AI tasks, builds, downloads, all interrupted. Keeping the machine awake with the display asleep doesn't work either: once the screen goes dark, screenshot-based visual capture gets a pure black frame.

ClamAwake's approach: attach a self-created virtual display to the system. After the lid closes, the virtual display takes over and the real screen goes dark — the machine keeps running, and visual capture is unaffected.

## Install & Use (everyone)

Since 0.4.0, installation and switching behave in two states (see `gate_service` in `status`):

- **Service mode (`gate_service=ready`)**: installation uses one admin authorization to install the root gate service `com.clamawake.gate`; after that, battery-mode ("Never sleep") switching and quitting go through an **in-app confirmation window** — click "Allow", **no admin password needed**. The service only accepts hold/release/state from the ClamAwake app itself (locked by CDHash) and only writes the fixed `pmset -a disablesleep 0|1`.
- **Fallback mode (`gate_service=not_installed|unavailable|mismatch`)**: when the service is not installed or is unhealthy, ClamAwake falls back to 0.3.11 behavior — an admin password dialog for guard changes; the two-round preview still applies.

Three steps (manual DMG):

1. Download the latest `ClamAwake.dmg` from [Releases](../../releases) and open it;
2. Drag ClamAwake into the Applications folder;
3. In Applications, **right-click ClamAwake → Open** (needed the first time to pass macOS's protection for unsigned apps). A shell icon appears in the menu bar.

Click the menu bar icon → "Start Lid-Closed No-Sleep", done. From then on, closing the lid: the machine keeps running your tasks while the screen stays off. Click "Stop Lid-Closed No-Sleep" or quit the app to restore.

- **Install the gate service (one admin authorization)**: an app installed from the DMG starts in fallback mode — for password-free switching, click menu bar menu "掌闸服务" → "安装掌闸服务（一次授权，之后开关免密）…" and authorize once; or install/upgrade via the one-command `install.sh` (which installs the service with the same single authorization).
- **One-command install/upgrade (`install.sh`)**: `curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh` is also two-round — the first run only prints the preview (`needs_user_auth=yes` + `prompt_text`, exit code 5, no dialog, no change); relay `prompt_text` to the user, wait until they are ready, and re-run the same command **within 5 minutes** to get the one admin authorization dialog. Cancel = exit 4 (nothing installed, nothing changed); failure = exit 1; on success it prints `readme`. **An install/upgrade also clears any residual sleep guard to 0** (actual `SleepDisabled=1` or old state owned → `pmset 0` first and verify); the first-run `prompt_text` states this and the auto-resume conditions. **Whether the keep-alive is restored after upgrade is decided by root itself**: only when the old root state is valid and `desired=true` and `gate_owned=true` (an active authorized guard hold actually existed) does it auto-resume the keep-alive (and clear the local resume key); otherwise (first upgrade from 0.3.11, plugged-only keep-alive, residual guard, app not running, corrupt state) it does **not** auto-resume and deletes the local `resumeKeepAliveOnLaunch` key — the user starts manually via the menu or the CLI two-round + confirmation window.
- **Right-click the menu bar icon** to start/stop Lid-Closed No-Sleep directly (hidden shortcut; left-click still opens the menu);
- **No-sleep range**: under "Start Lid-Closed No-Sleep" the menu offers two options — **Never sleep** by default:
  - Service mode: start/stop each pop an in-app **confirmation window** (click "Allow", no admin password; "Cancel" or no click for 120 s = no change); clicking the switch in the menu acts directly without a confirmation window.
  - Fallback mode: start/stop each pop one admin password dialog (skipped when the guard is already in place).
  - The system-level sleep disable comes and goes with the switch, so stopping truly restores default sleep, and a closed lid never sleeps, plugged in or on battery; the computer rarely leaves the desk? Choose **Only when plugged in** (zero passwords, no system settings touched).
- **`mode` switching and `quit` are also two-round** (CLI): every guard-changing `start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit` first returns only a preview with no dialog (exit 5); only a re-run within 5 minutes (after relaying) pops the confirm/password window. Cancel or timeout = no guard change: the whole `mode` switch does not take effect; `quit` in service mode does not quit (fallback mode still quits as before, 0.3.11 behavior).
- **Auto-resume is governed by the gate service's `desired`**: in service mode, if the app is killed/crashes after a normal start, relaunching restores the keep-alive and guard (no confirmation window); but **there is no auto-resume after quit** (likewise after `stop`/auto-stop/`mode plugged`; start manually again) — forging the local `resumeKeepAliveOnLaunch` default has no effect. The `.resume` decision carries a ticket (bound to decision/mode/path/desired) and **re-reads `state.desired` right before the real hold; no hold unless true**; an `allowPlugged` decision followed by a switch to `battery` is denied and rolls back, clearing the resume key; a fallback decision never turns into a service-path hold without confirmation; the 2.5 s retry re-evaluates desired/mode each time. Read `gate_desired=yes|no|unknown` in `status`. After an upgrade/install without auto-resume (see above) the local resume key is cleared; fallback mode's old local-key behavior applies only to ordinary relaunches.
- **Crashes/kills and auto-stop**: in service mode the gate service releases the guard automatically when the app crashes/is killed (target ≤2 s), and auto-stop also releases it with no residue; fallback mode keeps the 0.3.11 boundary (auto-stop does not release the guard; no crash self-healing; residue is cleared via the menu's "Restore default system sleep" or the next `stop`).
- For auto-start: enable "Launch at Login" in the menu;
- **Uninstall the gate service (back to password authorization)**: menu "掌闸服务" → "卸载掌闸服务（恢复密码授权）…", or `sh install.sh --uninstall` (two-round + one admin authorization); uninstall restores default sleep and stops ClamAwake first, then the app falls back to admin password authorization. **Dragging the app to the Trash does not remove root service files** — uninstall the gate service before removing the app; if left behind, the service has no lease, exits when idle and does not hold the guard (safe), but `/Library` files remain (first-aid commands in [docs/MAINTENANCE.md](docs/MAINTENANCE.md)).
- To uninstall the app: uninstall the gate service first, quit the app, then drag ClamAwake from Applications to the Trash; if the guard is still on (`sleep_guard=on`), click "Restore default system sleep" in the menu first or run `sudo pmset -a disablesleep 0` manually.
- **Promise grading**: "lid closed = no sleep" is guaranteed by "Never sleep" (mechanism level); "Only when plugged in" behavior has been field-tested for days on a 16-inch MacBook Pro (M-series); behavior may differ on other models / macOS versions — if the machine still sleeps with the lid closed, please open an issue (attach recent `pmset -g log` output).
- **Known boundaries (stated honestly)**: the DMG is still ad-hoc signed (no Developer ID, not notarized); **under ad-hoc, the admin authorization prompt cannot be cryptographically bound to the installer payload**, and in-app install/repair/uninstall still runs `gate-service.sh` from the user-writable app as root through that admin authorization (defense in depth: root staging, re-validation, inline uninstall — but not cryptographically solved without a Developer ID; residual risk in [SECURITY.md](SECURITY.md)); the gate service treats `pmset -a disablesleep` as an exclusive resource — **do not use LidKeep or manual `pmset` on the same switch at the same time**; same-user processes can still run/drive the ClamAwake app itself (guard-changing commands are bound by the two-round handshake + confirmation window; test hooks activate only in test-signed copies; closing the guard is the safe direction).

> The current DMG is ad-hoc signed, which is why step 3's right-click is needed the first time; proper signing & notarization will remove that step. For the security boundary and vulnerability reporting, see [SECURITY.md](SECURITY.md); for the gate service's mechanism, status fields and troubleshooting, see "Gate service (since 0.4.0)" below.

## Automatic stop (since 0.3.11)

> Version note: 0.4.0 has not been released yet; the current Release (0.3.10) does not include this section. Check the Releases page after 0.4.0 ships. The 0.3.11 automatic-stop rules remain in effect in 0.4.0; the cleanup boundary is now two-state (service mode / fallback mode, see below).

0.3.11 adds three rules that **automatically stop the keep-alive** when the limit is hit (the virtual display disappears and the assertion exits), so you no longer have to watch it. Battery and thermal protection are on by default; the countdown is off by default.

| Rule | Default | Trigger and range |
|---|---|---|
| Stop at low battery | On, 20% | **Only while on battery**; stops when the battery percentage is `<=` the threshold; threshold 5–95%, menu presets 10/15/20/25/30/40/50%, custom values via CLI; percentage is rounded down (20.6% counts as 20%); if the battery reading is unavailable, the rule does not fire (threshold protection is then inactive) |
| Stop at high thermal pressure | On | System thermal state (`ProcessInfo.thermalState`, not a body-temperature reading) at `serious` or `critical`; not configurable |
| Countdown | Off | 1–1440 minutes; starts when the keep-alive enters the running state; changing the duration while running restarts the count from the new value, switching back to off cancels it; `countdown 0` is the same as `off` |

Evaluation order is fixed: **thermal → countdown → battery**, first hit wins. Once the keep-alive is running, the rules are evaluated immediately, then every 5 seconds, and immediately on power-source changes, thermal-state changes, and rule changes while running.

**Preflight before starting**: `start` runs the same rules first (battery and thermal only; the countdown is not involved). If a limit is already crossed, starting is refused — no virtual display is created and no admin dialog appears (not even after skipping the two-round preview in battery mode); `status` shows `phase=stopped` and `last_auto_stop=battery|thermal`, `start-blocked` is written to the log, and the top of the menu shows "Not started last time: …". A rejected attempt also clears any pending two-round preview marker, so once conditions recover the next `start` announces again (exit code 5) instead of popping the dialog directly. Preflight rejection neither writes nor clears `resumeKeepAliveOnLaunch` (an existing true resume intent is kept and retried on the next launch once conditions allow). Plug in, let the Mac cool down, or turn the rule off, then start again. **Running `start` while already running/starting is a no-op** (no preflight, no change to `last_auto_stop`).

**Menu and CLI**: left-click the menu bar icon → "Automatic Stop" submenu to toggle battery/thermal stopping, pick a battery threshold, and pick a countdown (off / 15 / 30 / 60 / 120 minutes); the top of the menu shows "Last automatic stop: …" for a real auto-stop or "Not started last time: …" for a preflight rejection, plus the remaining countdown while running. On the command line:

```sh
ClamAwake battery-stop on|off|<5-95>   # stop at low battery (default 20%, only on battery)
ClamAwake thermal-stop on|off          # stop at high thermal pressure (default on)
ClamAwake countdown off|0|<1-1440>     # countdown auto-stop (minutes; starts on start/resume)
```

None of these commands pops a dialog or uses the two-round authorization handshake; each returns the latest `status`. New fields: `battery_stop=20|off`, `thermal_stop=on|off`, `countdown=off|<minutes>`, `countdown_remaining=<seconds left>` (only while running with a countdown), and `last_auto_stop=` or `battery|thermal|countdown`. Events are written to `~/Library/Logs/ClamAwake/shell.log` as single lines `auto-stop reason=<reason> <key=value readings>` or `start-blocked reason=<reason> <readings>`, with ISO 8601 timestamps (e.g. `auto-stop reason=battery battery_percent=25 threshold=30`; no `detail` field; every preflight rejection writes a line). Desktop notifications are best-effort and may not appear on the lock screen, under Do Not Disturb, or without notification permission — rely on `status`, the menu, and the log.

**Battery-mode boundary and promise grading (important; two states since 0.4.0)**:

- **Automatic stop in plugged mode = complete stop**: the virtual display disappears, `caffeinate` exits, `protecting=no`; zero authorization, no residue.
- **Automatic stop in battery mode = depends on `gate_service`**:
  - **Service mode (`gate_service=ready`)**: the app releases the guard through the gate service and clears the auto-resume authorization — `sleep_guard=off`, `gate_lease=none`, `gate_desired=no`, no residue, and no auto-resume on the next launch (`shell.log` has `gate-write path=service action=release source=auto`). No confirmation window. If release fails, `auto-release-failed` is logged and retried once; if it still fails, the menu shows a residue warning and "Restore default system sleep" or the next `stop` clears it.
  - **Fallback mode (not installed / unavailable / mismatch)**: keeps the 0.3.11 boundary — the engine and assertion stop (`protecting=no`), but `sleep_guard` may remain `on`; no guard-release authorization dialog is popped when nobody is present. The Mac is still kept awake by the pmset guard; the menu shows "⚠ System-level sleep disable is still on" and a "Restore default system sleep" item. With the user present, clicking it and entering the admin password restores default sleep (or the next manual stop/quit releases the guard too).
- **Therefore the low-battery threshold in battery mode is not over-discharge protection**: it only stops the virtual display and assertion; it does not guarantee the Mac goes to sleep or that the battery stops draining. A thermal stop likewise only sheds the virtual display load and does not guarantee cooling.

**Restart semantics**: rule settings (switches, thresholds, countdown duration) persist; the countdown deadline lives only in memory and uses a monotonic clock, so when the app restarts or `resumeKeepAliveOnLaunch` restores the keep-alive, the countdown **restarts from when running is entered**. Stopping or a failed start clears the countdown; changing battery/thermal rules does not reset it. `last_auto_stop` is also in-process only and is empty after restarting the app; check `shell.log` for events across restarts.

**Verification status (0.4.0, final after re-review passed, closed 2026-12-29 15:00)**: the independent review's C-1/C-2/I-1..I-5 and minor findings were fixed; **re-review (`复评（修复后）` in the review record, 14:48–15:12) passed: spec ✅ pass (with pre-release conditions) / quality approved; 0 new Critical / 0 Important; all previous findings closed; 3 new Minor + 1 test observation recorded in a ledger (non-blocking)**. Readings: unit tests 202/202 (App 105 + Gate 97), installer script tests 572/572, service integration e2e (fake engine) **1016 PASS / 0 FAIL (scenarios 1–21; new 20 C-2 / 21 I-1; single-instance)**, auto-stop regression (fake engine) 98/0; **final build 15:00** (0.4.0/12/protocol 1): App CDHash `365d0487…`, daemon `1edf5651…`, **DMG rebuilt at 15:00**, `hdiutil verify` VALID, DMG inner App/daemon == dist (independently checked in re-review). The C-1 symlink/bare-path negative cases are covered by `GateEnvironmentTests` + the re-review's independent isolation proof + the e2e scenario 1 static assertion (e2e does not run a symlink real-world negative case). **Automated integration uses a fake-engine stub — it does not start the real vd-engine or create a virtual display**. **Manual acceptance (2026-12-29 15:21–15:26, user present; 0.4.0 installed locally)**: B (two-round `install.sh` + one admin authorization; first upgrade from 0.3.11 → `resume_desired=0`, residual guard cleared, no auto-resume), D (AI two-round + in-app confirmation window **Allow** path start/stop/start; no admin password dialog), G (`kill -9` app → **auto guard release in ≤0.25 s**, `desired` kept, auto-resume after cleanup with no confirmation window) have been tested on hardware; **real vd-engine display creation is verified on hardware (display 5/6/7)**; lid-closed L3 still needs human confirmation. **Still to verify on hardware**: menu clicks (C, user to click when convenient), `mode`/`quit` dialogs (E), other commands (F), real auto-stop scenario (H), real reboot/power-loss (I), uninstall/rollback (J), manual DMG install (K), copy/mismatch (L), post-uninstall cleanup (M), forged resume (N), cancel/timeout real dialogs. **Known limitations**: after SIGKILL of the app, child processes `vd-engine`/`caffeinate` remain orphaned (cleaned manually this time; follow-up card); the first `status` right after install once returned `gate_service=unavailable` (cold-start race; 0.56 s cold start normal). **Not pushed, not tagged, not released** (release pending user decision). **Test note: `gate-service-e2e.sh`/`auto-stop-e2e.sh` must not run concurrently (shared fixed defaults domains / global pkill interfere) — run single-instance and serially; a shared single-instance lock `/tmp/clamawake-gate-e2e.lock` is implemented (atomic mkdir lock + pid, stale lock auto-cleared, released via trap; a second instance ABORTs)**. On the 15:00 final build a single-instance full rerun passed: e2e 1016/0 (scenarios 1–21), auto-stop 98/0, swift test 202/202, gate-install-test 572/572; see [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md).

## Gate service (since 0.4.0): password-free switching, automatic release and auto-resume

0.4.0 adds a root daemon `com.clamawake.gate` (installed in `/Library/PrivilegedHelperTools/`, plist in `/Library/LaunchDaemons/`; `RunAtLoad=true`, launched on demand by launchd, exits when idle), installed with the one admin authorization during installation. Its purpose: battery-mode switching and quitting no longer need an admin password each time, and the guard releases itself when the app crashes/is killed or auto-stops.

- **What it does**: accepts only `hold` / `release` / `state` messages from the ClamAwake app itself (locked by Hardened Runtime + CDHash); writes only the fixed `pmset -a disablesleep 1|0` (no entry point to execute arbitrary commands or pass pmset arguments). A connection is a lease: while the app process lives the lease lives; when the connection breaks (killed/crash), the lease is released and the guard is released automatically.
- **What it does not do**: it does not start the engine/virtual display/login item/`vd-engine`; no network; does not read user files; no "arbitrary root command" capability.
- **Two-round handshake and confirmation window**: guard-changing CLI commands (`start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit`) still take two rounds (first run exit 5 preview); the second round pops the in-app confirmation window in service mode (Allow/Cancel, 120 s timeout = cancel; clicking Allow needs no admin password), or the admin password dialog in fallback mode. Menu/right-click/auto-stop/startup resume never pop a confirmation window.
- **Cancel semantics**: start rolls back (back to `phase=stopped`); stop leaves the state unchanged; a `mode` switch does not take effect at all; `quit` in service mode does not quit (fallback mode still quits as before).
- **Five new read-only `status` fields** (old fields and order unchanged, appended after `last_auto_stop`):

| Field | Values | Meaning |
|---|---|---|
| `gate_service` | `ready` / `not_installed` / `unavailable` / `mismatch` | Gate service state: ready / not installed / pin exists but service unreachable or rejected / protocol version mismatch |
| `gate_lease` | `held` / `none` | Whether this app currently holds a service lease |
| `gate_pending` | `confirm` / `apply` / empty | `confirm`=confirmation window awaiting a click; `apply`=password dialog/RPC/guard write/reconnect in flight; empty=idle |
| `gate_last_result` | `applied` / `cancelled` / `timeout` / `failed` / empty | Result of the most recent guard operation (empty = no guard operation since launch, or a new one started) |
| `gate_desired` | `yes` / `no` / `unknown` | Auto-resume authorization from the root state; always `unknown` in fallback mode |

- **`gate_service` and fallback**: `not_installed` (never installed / uninstalled) → fallback password path, menu offers installation; `unavailable` (pin exists but service unreachable/rejected/booted out; or the app's content/Info.plist was modified without re-signing so SecCode validity fails; or a different build was re-signed so the CDHash no longer matches) → fallback password path, menu offers "修复掌闸服务（重新授权）…" to re-pin; `mismatch` (protocol versions differ) → fallback password path, reinstall the matching version. Probe retries once on `unavailable` (total ≤ ~1.15 s) to reduce false fallback when the daemon is cold-starting after an idle exit. After a lease is held and the service is lost: the app reconnects within ~4 s (only if `gate_desired=yes`); on failure it rolls back the keep-alive (stops the engine, clears resume, `gate-lease-lost action=rollback`). **Once an operation entry has probed ready, an RPC failure does not fall back to a password dialog** — it is handled as a failure and the next entry may fall back.
- **Auto-resume (`desired` is the only authorization)**: `desired=true` means "the last explicitly started hold has not been explicitly closed"; only then does the app auto-hold on launch or reconnect (no confirmation window). **`.resume` gets a ticket at decision time (bound to decision/mode/path/desired) and re-reads daemon `state.desired` right before the real hold; no hold unless true**; an `allowPlugged` decision switched to `battery` is denied and rolls back, clearing the resume key; a fallback decision never turns into a service-path hold without confirmation; the 2.5 s retry re-evaluates each time (review C-2). `stop`/`quit`/auto-stop/`mode plugged`/engine teardown set it false — **there is no auto-resume after quit in service mode**; start manually again. The local `resumeKeepAliveOnLaunch` is only a hint: with `desired=false`, forging `defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true` does not start, does not hold and does not pop a confirmation window; the app clears the local key and logs `resume-denied reason=desired-false`. If `gate_desired` cannot be read, the app fails closed (no auto-start, `resume-deferred reason=desired-unknown`). **On upgrade/install the root transaction reads the old root state and actual `pmset` itself**: `resume_desired=1` only when the old state is valid and `desired=true` and `gate_owned=true` (auto-resumes battery keep-alive); first upgrade from 0.3.11, plugged-only keep-alive, residual guard, app not running, corrupt state → `resume_desired=0`, and `install.sh` deletes the local resume key and does not auto-start the keep-alive — start manually (menu or CLI two-round + confirmation) (review I-2).
- **Crash and power-loss self-healing (service mode only)**: app killed/crashes → kernel breaks the connection → service releases the guard (target ≤2 s; `gate.log` has `disconnect-release … desired=kept`), `desired` is kept, and relaunching the app auto-resumes; service daemon killed/crashes → launchd restarts it and it reconciles on startup (guard to 0, `desired` kept) → the app reconnects and holds; both die / power loss / forced restart → the next service start (boot `RunAtLoad`) reconciles the guard off. **Fallback mode has none of this self-healing**.
- **Uninstall/fallback**: menu "掌闸服务" → "卸载掌闸服务（恢复密码授权）…" or `sh install.sh --uninstall` (two-round + one admin authorization) removes `/Library/LaunchDaemons/com.clamawake.gate.plist`, `/Library/PrivilegedHelperTools/com.clamawake.gate`, `/Library/Application Support/ClamAwakeGate/` (pin/state) and `/Library/Logs/ClamAwakeGate/`, and restores the guard to 0; the app immediately falls back to the admin password path. First-aid commands are in [docs/MAINTENANCE.md](docs/MAINTENANCE.md).
- **Troubleshooting entry points**: app log `~/Library/Logs/ClamAwake/shell.log` (`gate-*`/`resume-*` lines); service logs `/Library/Logs/ClamAwakeGate/gate.log` and `stdio.log`; `launchctl print system/com.clamawake.gate`; state `/Library/Application Support/ClamAwakeGate/state.plist` (`desired`/`gate_owned`). Common issues (unavailable/mismatch/residue/re-pin/auto-resume not working) are in [docs/MAINTENANCE.md](docs/MAINTENANCE.md).
- **Test environment variables**: all `CLAMAWAKE_TEST_*` take effect only in a **test-signed copy**: `CLAMAWAKE_TEST_PORT` set, `Bundle.main.bundleIdentifier` non-nil and ≠ `com.clamawake.app`, **the process's code-signing identifier == bundle id and ≠ the production id** (all four conditions; symlink/bare-path launches of the real build and modified-Info.plist-without-re-sign do not activate hooks — review C-1). **Do not set them in a production installation.**
- **Exclusive pmset**: the gate service treats `pmset -a disablesleep` as an exclusive resource — `hold` sets the guard to 1 (taking ownership even if something else set it), and `release` sets it to 0 when the lease count reaches zero (even if something else set it). **Do not use LidKeep or manual pmset on the same switch at the same time.**

**That's everything you need.** The sections below are written for command-line users and readers curious about the internals — if the menu bar app covers you, feel free to stop here.

## Command-line users (geeks / AI engineers)

Beyond the menu bar app, the repo ships two CLI tools and the full build chain:

- `vd-engine` — the virtual display engine (create / inspect virtual displays, plus a `doctor` environment self-check)
- `mirror-probe` — the display mirroring tool (create / remove mirrors between the virtual display and the built-in display)
- Menu bar shell source lives in `shell/`; `scripts/make-dmg.sh` produces `dist/ClamAwake.dmg` in one command

### The app's built-in CLI (v0.3.4+)

The menu bar app itself can be driven from the command line: commands are sent to the running app and take exactly the same path as the menu and the right-click, so there is one no-sleep state, not two.

```sh
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # phase / display_id / protecting / login / sleep_guard / mode / power / battery_stop / thermal_stop / countdown / countdown_remaining / last_auto_stop / gate_service / gate_lease / gate_pending / gate_last_result / gate_desired
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake start --wait # start and wait until the display is up (or failed)
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake stop
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake toggle      # same as right-click
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake login on|off
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake mode plugged|battery   # battery = Never sleep (guard changes: two-round + in-app confirmation window in service mode, admin password in fallback); plugged = Only when plugged in
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake battery-stop on|off|<5-95>   # stop at low battery (default 20%, only on battery)
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake thermal-stop on|off          # stop at high thermal pressure (default on, serious and above)
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake countdown off|0|<1-1440>     # countdown auto-stop (minutes; default off, starts when running)
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake quit        # quit the app (two-round + confirmation window in service mode when a guard is held; cancel/timeout does not quit)
```

If the app is not running, every command except `quit` launches it first (`open -b com.clamawake.app`). Output is `key=value` lines, easy to consume from scripts. **Since 0.4.0**: guard-changing `start`/`stop`/`toggle`/`mode`/`quit` take two rounds (first run exit 5 preview; the second round pops the window); service mode pops an in-app confirmation window (click Allow, no password), fallback mode pops the admin password dialog; `status` appends five lines `gate_service`/`gate_lease`/`gate_pending`/`gate_last_result`/`gate_desired` (see "Gate service" above).

### First run (CLI)

Prerequisites: macOS with [Xcode Command Line Tools](https://developer.apple.com/xcode/features/) (provides swiftc; if missing, run `xcode-select --install`).

### Step 1: Build

```sh
swiftc -O src/vd-engine.swift -o vd-engine
swiftc -O src/mirror-probe.swift -o mirror-probe
```

No output from either command means success — the directory now contains the two executables `vd-engine` and `mirror-probe`.

### Step 2: Environment self-check

```sh
./vd-engine doctor
```

stdout carries one check per line (`check=… result=…`); advice and warnings go to stderr. All five checks pass and exit code 0 means the environment is ready:

```text
check=private_class result=pass detail=CGVirtualDisplay available
check=caffeinate result=pass detail=/usr/bin/caffeinate present
check=displays result=pass detail=2 display(s) online, 1 builtin
check=keepalive_running result=pass detail=no vd-engine pid; no kya display; no caffeinate assertion
check=lid_sleep result=pass detail=SleepDisabled=1 (lid-close sleep disabled)
```

Two lines deserve attention (a warn doesn't block, but read the advice on stderr):

- `lid_sleep` warn → the machine will sleep when the lid closes. Disable it with the exact command printed on stderr: `sudo pmset -a disablesleep 1` (revert with `sudo pmset -a disablesleep 0`).
- `keepalive_running` warn → a no-sleep session is already running (engine process / kya-marked display / caffeinate assertion). Follow the stderr advice: reuse it, or end it with `kill -TERM <pid>` first.

### Step 3: Start the engine (foreground; keep this terminal open)

```sh
./vd-engine create 1800 1169 --hold
```

What happens: a virtual display of 1800×1169 (pixels 1800×1169, non-HiDPI) is attached to the system; stdout prints its display id (e.g. `22`), stderr prints diagnostics; the process then stays in the foreground holding that display — **Ctrl-C or closing the terminal destroys it**.

(1800 1169 is the logical resolution of a typical MacBook panel. We deliberately omit `--hidpi`: once the lid is closed this canvas is the machine's only display, and WindowServer compositing scales with pixel count — non-HiDPI cuts the lid-closed load to 1/4 of HiDPI while the logical layout stays the same. A keep-alive canvas is never looked at, so it needs no HiDPI. `1920 1080` works fine too.)

### Step 4: Close the lid

In another terminal:

```sh
caffeinate -d &
```

Then close the lid: the screen goes dark, the machine keeps running, and visual capture gets the virtual display's frame instead of black.

(Without sleep disabled and without the "external display + power" clamshell condition, closing the lid puts the machine to sleep — which is exactly what Step 2 handles.)

### (Optional) Mirror the virtual display onto the built-in display

For visual capture that needs "the same picture as the current session":

```sh
./mirror-probe mirror 1 22     # 1 = built-in display id (main=yes in vd-engine list), 22 = virtual display id
# stdout: mirrored
./mirror-probe status 22       # read-back verification: prints 1 (the built-in id); 0 when not mirrored
./mirror-probe unmirror 22     # undo: stdout: unmirrored
```

### Stop Lid-Closed No-Sleep

- Stop the engine: Ctrl-C in the engine's terminal (or from another terminal, `kill -TERM <engine-pid>`) — the virtual display dies with the process and the session-scoped mirror relationship lapses with it;
- To light the built-in panel up immediately: `caffeinate -u -t 3`.

## Usage

Running `vd-engine` or `mirror-probe` without arguments prints its usage; the notes below match it, and the program's own output is authoritative (usage and diagnostics are currently printed in Chinese).

### vd-engine

```text
用法:
  vd-engine create <W> <H> [--hidpi] [--hold]   建虚拟屏（逻辑分辨率 WxH），成功后 stdout 打印屏 id
  vd-engine remove <id>                          销毁指定虚拟屏
  vd-engine list                                 列出全部在线显示器（只读）
  vd-engine hi <id>                              打印指定屏的 HiDPI 情况（只读）
  vd-engine doctor                               环境自检+可执行建议（只读；有阻塞问题时退出码 1）

选项:
  --hidpi  逻辑 WxH、像素 2Wx2H（例: 1800 1169 --hidpi → 像素 3600x2338，HiDPI 档进模式列表）
  --hold   建完不退出，前台常驻持有该屏（Ctrl-C / SIGTERM 结束，屏随之销毁）

退出码: 0 成功 / 1 运行错 / 2 用法错
```

`remove` deliberately never fails silently: there is no cross-process destroy API, so the display you target is always held by another process — the tool explains what would actually destroy it.

In `list` output, rows with `kya=yes` are virtual displays created by this engine (vendor marker) and `main=yes` is the system's main display (usually the built-in panel).

### mirror-probe

```text
用法:
  mirror-probe mirror   <internalID> <virtualID>
  mirror-probe unmirror <virtualID>
  mirror-probe status   <displayID>
```

Direction convention: `mirror` makes the virtual display (virtualID/slave) mirror the internal display (internalID/master); `unmirror` removes virtualID's mirror relationship; `status` prints the CGDisplayMirrorsDisplay reading (read-only, no side effects).

### The lid-closed no-sleep recipe

```sh
vd-engine create 1800 1169 --hold &
caffeinate -d &
```

Then close the lid: the screen goes dark, the machine keeps running, and visual capture is unaffected. To undo, stop the engine process (Ctrl-C or `kill`), then run `caffeinate -u -t 3` to wake the display.

The canvas deliberately omits `--hidpi` (pixels 1800×1169, not 3600×2338): once the lid is closed it is the machine's only display, WindowServer compositing scales with pixel count, and non-HiDPI cuts the lid-closed load to 1/4 of HiDPI while the logical layout stays the same. The app's built-in tier follows the same setting (since 0.3.9).

### Running inside DeepSeek Harness (plugin form)

The DSH plugin now lives in its own repository: [zhangweijian97/dsh-clamawake](https://github.com/zhangweijian97/dsh-clamawake). It binds this app's engine to the DSH host lifecycle: host starts = the no-sleep recipe runs; host stops = its own children are terminated. An existing `kya=yes` display is reused, never duplicated, and an unexpectedly exited engine is restarted with backoff (1s → 30s).

The engine ships with this app; the plugin repository holds code only — install ClamAwake first, then the plugin. See the plugin README for installation details.

## For AI agents

The precise contract for automated invocation. Two conventions hold throughout: **stdout carries only machine-readable results** (display ids / `mirrored` / `unmirrored` / readings / doctor's `check=` lines); **diagnostics and executable recovery actions go to stderr**. Branch on exit code + stdout; never parse stderr text (stderr diagnostics are currently in Chinese — written for humans).

Agent manual (read it first — the runtime lesson itself): `ClamAwake readme` — available right after install; this section (the README file) is the signpost.

### Install (agents can do this; one admin authorization required)

The same `.app` users install — you can install it too, but since 0.4.0 installation **pops one admin password dialog** (to install the root gate service `com.clamawake.gate`); after that, battery-mode switching and quitting only need clicking "Allow" in the in-app confirmation window (no admin password). You cannot type the password for the user and cannot bypass authorization:

```sh
# one-command install (preferred; two-round: first run only previews, exit 5, no dialog, no change):
curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh
# First run prints needs_user_auth=yes + prompt_text=…, exit code 5:
#   relay prompt_text to the user, wait until they are ready, re-run the same command within 5 minutes to get the one admin authorization dialog.
#   Cancel = exit 4 (nothing installed, nothing changed); failure = exit 1; success = installed/replaced, keep-alive restored, readme printed.

# manual DMG install (fallback, when the one-command path is unavailable):
# skip if already installed; never overwrite an app that is running
test -d /Applications/ClamAwake.app && echo installed

curl -L -o /tmp/ClamAwake.dmg https://github.com/zhangweijian97/ClamAwake/releases/latest/download/ClamAwake.dmg
hdiutil attach /tmp/ClamAwake.dmg -nobrowse -readonly
cp -R "/Volumes/ClamAwake/ClamAwake.app" /Applications/
hdiutil detach "/Volumes/ClamAwake"

/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status   # also launches the app
```

- **Upgrading from an older version (e.g. 0.3.11) / wanting password-free switching** → still run `install.sh` (it replaces the app and installs the gate service, again with just one authorization); only skip if 0.4.0 is installed and the service is ready. Copying the app alone (`cp -R`) only gives fallback mode.
- **Manual DMG users**: dragging the app into `/Applications` only gives fallback mode (battery mode still needs the admin password). For password-free switching, ask the user to click menu bar menu "掌闸服务" → "安装掌闸服务（一次授权，之后开关免密）…" and authorize once; then `status` shows `gate_service=ready` and switching is password-free (confirmation window). Uninstall via the menu "卸载掌闸服务（恢复密码授权）…" or `sh install.sh --uninstall`.
- `/Applications` is writable by admin accounts (`drwxrwxr-x root:admin`) — no sudo needed; **but installing the gate service needs one admin authorization** (`install.sh` two-round / menu install).
- This path relies on curl downloads carrying no quarantine flag. If the target Mac still shows "unidentified developer", ask the user to right-click-open once — **do not clear the flag with `xattr -d com.apple.quarantine`**;
- Version check: `/Applications/ClamAwake.app/Contents/Resources/vd-engine version` (0.4.0); `status` field `gate_service` (`not_installed`/`ready`/`unavailable`/`mismatch`);
- Below, `ClamAwake` means `/Applications/ClamAwake.app/Contents/MacOS/ClamAwake`, and `vd-engine` means `/Applications/ClamAwake.app/Contents/Resources/vd-engine`;
- If your runtime supports skills, `skills/clamawake/SKILL.md` in this repo is the same playbook in skill form; `ClamAwake readme`, the skill and this section are kept in sync.

### Decision table (user intent → action)

| The user says | You do |
|---|---|
| keep running with the lid closed | pick the mode from the user's words and `power` in `status` (see below), `start --wait`, then poll `status` until `protecting=yes` (in service mode also `gate_lease=held`, `gate_pending=` empty, `gate_last_result=applied`) |
| stop after this task | same; you own the cleanup (see "Cleanup"). Battery/thermal auto-stop is on by default; to stop at a set time, run `countdown` (15/30/60 or 1–1440 minutes; off by default) before `start` |
| run for a limited time / stop on a timer | `ClamAwake countdown 15` (or 30/60/1–1440 minutes; changing it while running restarts the count), then `start --wait`; `countdown off` cancels |
| battery/thermal auto-stop is too noisy or needs turning off | `battery-stop off` / `thermal-stop off`; turn back on with `on` or set a threshold via `battery-stop 25` |
| done / save power | `ClamAwake stop` (CLI two-round; in service mode click Allow in the confirmation window = clean stop; Cancel = nothing happened) |
| why did it sleep anyway | `vd-engine doctor` (`lid_sleep`), then `status` (`mode`, `power`, `gate_*`) |
| start at login | `ClamAwake login on` |
| check / repair / uninstall the service | `gate_service` in `status`; on trouble use menu "掌闸服务" → "修复掌闸服务（重新授权）…"; uninstall via the menu or `install.sh --uninstall` |

`mode` values are named by *coverage*, not by condition — reading them literally gets it backwards:

| Value | Actual meaning | Authorization |
|---|---|---|
| `mode battery` (default) | **never sleep on any power source** | guard-changing switches: two-round + in-app confirmation window (click Allow, no admin password needed); skipped when the guard/lease is already held; in fallback mode two-round + admin password dialog (you cannot type the password) |
| `mode plugged` | **only while on AC power** | none; switching from battery while a lease/guard is held → two-round + confirmation window (fallback mode: two-round + password dialog) |

Pick: user needs lid-closed on battery too → `battery` (hand the approval/confirmation to the user); plugged-in workloads only → `plugged`. **Order matters**: `start` uses the current mode — set `mode` first, then `start --wait`.

Battery-mode start/stop pops a window: in service mode an in-app **confirmation window** (Allow = keep-alive/guard takes effect, `status` shows `protecting=yes` and `sleep_guard=on`; Cancel or no click for 120 s = start rolls back to `phase=stopped`); in fallback mode the system admin password dialog (Allow = takes effect; Don't Allow = rollback; run `start` again to retry). **`mode` switching and `quit` are also two-round when they change the guard** (the 0.3.11 note saying mode/quit are not two-round is obsolete): cancel/timeout = the whole `mode` switch does not take effect, `quit` in service mode does not quit (fallback mode still quits on cancel, 0.3.11 behavior).

**Automatic stop (on by default, no dialog, not part of the handshake)**: in battery mode on battery power, battery `<=` threshold (default 20%, configurable 5–95) or thermal state at `serious` or above (`thermal-stop off` disables it) automatically stops the keep-alive; the countdown is off by default — `countdown 15|30|60|<minutes>` sets 1–1440 minutes (`countdown off` or `countdown 0` cancels). Read `battery_stop` / `thermal_stop` / `countdown` / `last_auto_stop` from `status`; after an automatic stop, `last_auto_stop=battery|thermal|countdown` and `protecting=no`, with events in `~/Library/Logs/ClamAwake/shell.log` (`auto-stop reason=… <readings>` lines). **Running `start` while already running/starting is a pure no-op** (no preflight, no clearing of `last_auto_stop`, no notification, no log). Preflight runs the same policy before starting: if a limit is already crossed, `start` is refused (`phase=stopped`, `last_auto_stop=battery|thermal`, `start-blocked reason=… <readings>` in the log) without creating a display, popping authorization, or issuing a two-round preview; a rejection clears any old two-round preview marker, so once conditions recover the next `start` must announce again from `exit 5`; preflight rejection neither writes nor clears `resumeKeepAliveOnLaunch` (an existing true value is kept and retried on the next launch once conditions allow, and in service mode also requires `desired=true`). **`last_auto_stop` carries both reasons — auto-stop and preflight rejection**: the menu distinguishes "Last automatic stop: …" vs "Not started last time: …", and the log distinguishes `auto-stop` vs `start-blocked` lines. **Auto-stop cleanup is two-state**: in service mode (`gate_service=ready`) the guard is released through the gate service and the auto-resume authorization is cleared — `sleep_guard=off`, `gate_lease=none`, `gate_desired=no`, no residue (`shell.log` has `gate-write path=service action=release source=auto`); in fallback mode (not installed/unavailable/mismatch) the 0.3.11 boundary remains — **automatic stop in battery mode does not release the system sleep guard by itself**: with `sleep_guard=on` left over, the Mac still will not sleep and this is not a clean finish — ask the user, when present, to click "Restore default system sleep" in the menu bar and enter the password (or run `stop` once more for authorization). The low-battery threshold in battery mode is not over-discharge protection. Notifications are best-effort and are not evidence. `last_auto_stop` is in-process and empty after a restart; use the log across restarts.

### Authorization handshake (exit code 5)

Every command that would pop a dialog/confirmation window — any guard-changing `start` / `stop` / `toggle` / `mode battery` / `mode plugged` / `quit` — takes two rounds:

1. The first run **does not execute and pops nothing**: stdout prints `needs_user_auth=yes` and `prompt_text=…`, exit code **5**;
2. Relay the `prompt_text` wording to the user, wait until they say they are ready, then re-run the same command (valid for 5 minutes) — only this second round actually executes and pops the window.

`prompt_text` names the window type: in service mode it contains "确认窗" and "无需输入管理员密码" (in-app confirmation window; click Allow, no password); in fallback mode it contains "管理员授权窗" and "输密码" (system password dialog). Re-running without relaying defeats the announcement: the user gets an unexpected popup. Re-running after 5 minutes starts a fresh first round. If the guard is already at the target value (dialog-free path) the command skips the handshake and runs directly. `install.sh` (install/uninstall) announces the same way (exit code 5). Non-guard commands (`status`, `login`, `battery-stop`, `thermal-stop`, `countdown`, `readme`, `help`) never take the handshake; menu/right-click/auto-stop/quit teardown never pop a confirmation window.

**The second round returns a status snapshot immediately**: do not report "it took effect" — poll `status` (0.5–1 s apart, up to ~150 s to cover the 120 s confirmation timeout) until `gate_pending=` is empty and `gate_last_result` has settled (for `quit`, until the process is gone / the control port is unreachable). `gate_pending=confirm`=confirmation window awaiting a click; `gate_pending=apply`=password dialog/RPC/guard write/reconnect in flight; do not grab readings while in flight.

**Cancel/timeout = no guard change** (`gate_last_result=cancelled|timeout`): start rolls back (`phase=stopped`, `resumeKeepAliveOnLaunch=false`); stop leaves the state unchanged (running: `protecting=yes`, `sleep_guard=on`, `gate_lease=held`); the whole `mode` switch does not take effect; `quit` in service mode does not quit and leaves keep-alive/guard unchanged (fallback mode still quits on cancel).

`ClamAwake readme` — prints the agent manual (read it first; three moments: minimal script + taboo list + acceptance criteria; the runtime layer).

### Service mode, confirmation window, auto-resume and uninstall (0.4.0)

- **Two paths**: `gate_service=ready` in `status` → service path (in-app confirmation window); `not_installed`/`unavailable`/`mismatch` → fallback osascript admin password path (0.3.11 behavior). `unavailable` usually means the pin and the current app's CDHash no longer match (only the app was copied, build changed, or the service was booted out); `mismatch` means protocol versions differ. Once an operation entry has probed ready, an RPC failure **does not fall back to a password dialog**; handle it as a failure and the next entry may fall back. After a lease is held and the service is lost, the app reconnects within ~4 s (only if `gate_desired=yes`); on failure it rolls back the keep-alive and logs `gate-lease-lost action=rollback`.
- **New status fields (read-only, appended after `last_auto_stop`)**: `gate_service=ready|not_installed|unavailable|mismatch`, `gate_lease=held|none`, `gate_pending=confirm|apply|empty`, `gate_last_result=applied|cancelled|timeout|failed|empty`, `gate_desired=yes|no|unknown`.
- **Auto-resume is governed by root `desired`**: in service mode the local `resumeKeepAliveOnLaunch` is only a hint — **forging resume has no effect** (`desired=false`: `defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true` does not start, does not hold, does not pop a confirmation window; the app clears the local key and logs `resume-denied reason=desired-false`); **there is no auto-resume after quit in service mode** (same after `stop`/auto-stop/`mode plugged`; restart needs a manual `start` two-round). After a crash/kill, if the last hold was explicitly started and not explicitly closed (`desired=true`), relaunching the app auto-resumes keep-alive and guard (no confirmation window). **The `.resume` decision carries a ticket (decision/mode/path/desired) and re-reads `state.desired` right before the real hold — no hold unless true**; `allowPlugged` → `battery` switch is denied and rolls back clearing the resume key; a fallback decision never turns into a service-path hold without confirmation; the 2.5 s retry re-evaluates each time (C-2). If `gate_desired` cannot be read → fail-closed (`resume-deferred reason=desired-unknown`, no auto-start). **Upgrade/install**: root only carries auto-resume over when the old state is valid and `desired=true` and `gate_owned=true`; first upgrade from 0.3.11, plugged, residual guard, app not running → `resume_desired=0`, the local resume key is deleted and there is no auto-resume — start manually (`start` two-round) or via the menu (I-2). Fallback mode keeps the old local-key behavior (after upgrade the local key is deleted, so no auto-resume either).
- **Auto-stop/crash two-state**: in service mode auto-stop releases the guard and clears desired (`sleep_guard=off`, `gate_lease=none`, `gate_desired=no`, no residue); app crash/kill → disconnect releases the guard (target ≤2 s), desired kept; daemon crash → launchd restart + reconcile, app reconnects and holds. Fallback mode keeps the 0.3.11 boundary (auto-stop does not release the guard, no crash self-healing; residue cleared via the menu exit / next stop).
- **Uninstall/fallback**: menu "掌闸服务" → "卸载掌闸服务（恢复密码授权）…" or `sh install.sh --uninstall` (two-round + one admin authorization); after uninstall `gate_service=not_installed` and guard changes automatically fall back to the admin password path; uninstall clears `/Library` service files and logs, and deleting `state` removes desired. Uninstall the service before deleting the app (dragging to the Trash does not remove root files). On a service anomaly the menu offers "修复掌闸服务（重新授权）…" (re-pin = one admin authorization).
- **Test environment variable gate**: all `CLAMAWAKE_TEST_*` take effect only in a **test-signed copy** — `CLAMAWAKE_TEST_PORT` set, `Bundle.main.bundleIdentifier` non-nil and ≠ `com.clamawake.app`, **the process's code-signing identifier == bundle id and ≠ the production id** (all four conditions; symlink/bare-path launches of the real build and modified-Info.plist-without-re-sign do not activate hooks — C-1). **Do not set them in a production installation.**

### Exit code semantics (per source code and live measurement)

`vd-engine`:

| Exit code | Meaning | Triggered by |
|-----------|---------|--------------|
| 0 | success | `create` / `list` / `hi` / `doctor` completing normally (doctor warns still exit 0) |
| 1 | runtime error | display creation failed (private class missing / object construction failed / `applySettings:` rejected / not online within 3s); `remove` / `hi` target display not online; `list` with an empty online list; doctor found a blocking problem (fail) |
| 2 | usage error | no arguments, unknown subcommand, argument parsing failure (W/H not positive integers, invalid id, resolution above the 8192/16384 caps, doctor given extra arguments) |

`mirror-probe`:

| Exit code | Meaning | Triggered by |
|-----------|---------|--------------|
| 0 | success | `mirror` / `unmirror` took effect (read-back verified; stdout is `mirrored` / `unmirrored`); `status` prints the mirror target id |
| 1 | runtime error | either id not online; display configuration API failure; `mirror` / `unmirror` read-back not confirmed within 1s |
| 2 | usage error | no arguments, unknown subcommand, invalid id (non-numeric / 0 / internal and virtual ids identical) |

Note: `vd-engine remove` exits 1 for any online display — by design, not a malfunction (no cross-process destroy API; stderr explains the path that would actually destroy it).

### Step 0: environment self-check

```sh
vd-engine doctor    # exit 0 = no blocking problem (warns may continue) / 1 = blocking problem / 2 = usage error
```

stdout carries one `check=<key> result=<pass|warn|fail> detail=<…>` line per check; route on result:

- all pass → continue;
- `keepalive_running` warn → the engine pid / kya display id / caffeinate assertion are all in detail; if it's not a no-sleep session you meant to keep, `kill -TERM <pid>`;
- `lid_sleep` warn → disable sleep with the exact command on stderr (`sudo pmset -a disablesleep 1`);
- any fail → stderr explains; abort.

### Standard no-sleep session (every expected output measured live)

```sh
# 1) Create the display and hold it. stdout prints the display id (fflush'd, readable
#    immediately even when redirected to a file); stderr prints diagnostics.
vd-engine create 1800 1169 --hold >"$TMP/vd-id" 2>"$TMP/vd-err" &
for i in $(seq 1 30); do [ -s "$TMP/vd-id" ] && break; sleep 0.2; done
VIRTUAL_ID=$(cat "$TMP/vd-id")    # e.g. 22; the loop covers WindowServer's up-to-3s attach window
ENGINE_PID=$!
```

```sh
# 2) Inspect online displays (read-only, exit 0). kya=yes rows are ClamAwake virtual
#    displays; main=yes is the built-in display.
vd-engine list
# stdout first line: # 在线显示器 N 个（main=系统主屏）   ("N displays online, main = system main display")
# then one row per display: id=<n> main=<yes|no> builtin=<yes|no> active=<yes|no> asleep=<yes|no> mirror_of=<id|none> points=<WxH> pixels=<WxH> hidpi=<yes|no> vendor=… product=… serial=… kya=<yes|no>
```

```sh
# 3) (Optional, for visual capture) mirror the virtual display onto the built-in one:
#    <internalID> = the main=yes id from list
mirror-probe mirror "$INTERNAL_ID" "$VIRTUAL_ID"
# exit 0, stdout exactly one line: mirrored

# 4) Read-back verification (read-only, no side effects)
mirror-probe status "$VIRTUAL_ID"
# exit 0, stdout is the mirror target id (mirrored = built-in id, e.g. 1; not mirrored = 0)

# 5) Remove the mirror
mirror-probe unmirror "$VIRTUAL_ID"
# exit 0, stdout exactly one line: unmirrored
```

```sh
# 6) Teardown: end the engine — the virtual display dies with the process, and the
#    session-scoped mirror lapses with it (no need to unmirror first).
kill -TERM "$ENGINE_PID"
# verify teardown: vd-engine list no longer contains the $VIRTUAL_ID row
```

### Verification ladder (what you may claim)

- **L1 components**: `vd-engine doctor` all pass — environment only;
- **L2 app**: `status` shows `phase=running` and `protecting=yes` — the keep-alive is running, nothing more;
- **L3 outcome**: the machine actually stayed awake with the lid closed — **only a human can confirm; do not announce it for them**. Report "components ready; close the lid to confirm".

### Cleanup (leave no residue)

- Sessions you started, you stop: task done or user says "that's enough" → `stop` (or `quit`); if it ended by auto-stop, check the end state too;
- Done when `status` shows `protecting=no` **and** `sleep_guard=off`, and `vd-engine list` has no `kya=yes` display; **in service mode** also `gate_lease=none`, `gate_pending=` empty, `gate_last_result=applied` (`gate_desired=no` means the auto-resume authorization was cleared);
- A manual `stop` while the keep-alive is running (battery mode): in service mode a confirmation window pops — Allow = clean stop (`protecting=no`, `sleep_guard=off`, `gate_lease=none`), Cancel/120 s timeout = nothing happened, keep-alive continues (`protecting=yes`), stop again to retry (new two-round); in fallback mode password = clean stop, Don't Allow = nothing happened;
- If an automatic stop happened during the task (`protecting=no` and `last_auto_stop=battery|thermal|countdown`): **service mode is already clean** (`sleep_guard=off`, `gate_lease=none`, `gate_desired=no`; if `sleep_guard=on`, release failed or reconciliation is pending — use the menu's "Restore default system sleep" or run `stop` again); **fallback mode**: plugged mode is fully cleaned up, **in battery mode check `sleep_guard` again — if it is still `on`, this is not clean**; ask the user to click "Restore default system sleep" and enter the password (or run `stop` again for authorization) until `sleep_guard=off`; if already in the post-auto-stop residual state (`protecting=no` + `sleep_guard=on`), another `stop` only releases the guard — "Don't Allow" means the guard remains and the keep-alive stays stopped (do not report "keep-alive still running");
- Quit the app with `ClamAwake quit`: in service mode with a guard held it takes two rounds + a confirmation window — Allow = release then quit (desired becomes false, no auto-resume next launch); Cancel/timeout = **does not quit**, keep-alive and guard unchanged; with no guard to release it quits directly with `bye` and clears desired. Fallback mode keeps the old behavior (quit even if guard release is cancelled; residue is left for the menu exit);
- Never `kill` other vd-engine processes — they may belong to the menu-bar app or another tool.

### Error-handling conventions

- A preflight-blocked `start` is not a failure: `phase=stopped`, `last_auto_stop=battery|thermal`, and `status` still exits 0; a rejection clears the two-round preview marker, so after conditions recover the next `start` returns `exit 5` first — plug in / cool down / disable the rule before retrying, and do not hammer `start`.
- Out-of-range arguments (`battery-stop` outside 5–95, `countdown` outside 1–1440, etc.) are rejected by the CLI with exit code 2; exit code 5 is an authorization preview, not a failure.
- After exit code 5 you must relay `prompt_text` and wait until the user is ready before re-running; the second round's exit 0 is only an acknowledgement/snapshot — poll the end state as described in "Authorization handshake". User cancel/timeout: `gate_last_result=cancelled|timeout` — start rolls back, stop/`mode` leave the state unchanged, service-mode `quit` does not quit; report "cancelled / not acted on, nothing changed", never "took effect".
- Service-mode hold/release failure does not fall back to a password dialog: start rolls back the keep-alive, stop leaves the state unchanged, auto-stop logs `auto-release-failed` and retries once, and if it still fails the menu shows a residue warning ("Restore default system sleep" or the next stop clears it); a later operation entry that probes unavailable falls back automatically. On `gate_last_result=failed` read the `error` line and `~/Library/Logs/ClamAwake/shell.log` (`gate-write`/`gate-lease-lost`/`auto-release-failed`).
- Service lost rollback: `protecting=no`, `gate_lease=none`, `gate_last_result=failed`, `resumeKeepAliveOnLaunch=false`, `shell.log` has `gate-lease-lost action=rollback`; after repairing the service (menu "修复掌闸服务（重新授权）…") run `start` again (two-round).
- Service unavailable/mismatch: `gate_service=unavailable|mismatch` automatically falls back to the admin password path without holding a lease; `not_installed` offers the install entry in the menu; loss after a lease was held rolls back as above.
- Confirmation window not seen because the app is in the background: ask the user to look at the screen/menu bar; do not repeatedly re-run the second round (the marker is consumed and a new first round starts); `gate_pending=confirm` is observable, and after the timeout `gate_last_result=timeout`.
- Auto-resume did not happen: read `gate_desired` (`no` = last time ended with an explicit close/quit/auto-stop/mode plugged, so no auto-resume by design; `unknown` = desired unreadable, `resume-deferred` fail-closed); the local resume key is only a hint, forging it is ineffective (`resume-denied`).

Every non-zero exit code comes with a reason on stderr, and most carry an executable recovery action (e.g. `remove`'s full destruction path; `status`'s "reading untrustworthy" notice for offline ids; `mirror` naming which id is offline). Run the recovery action as printed; branch programmatically only on exit codes and stdout's `check=` / `id=` / reading lines.

## How it works

For readers who want the mechanism.

The core is macOS's private `CGVirtualDisplay` class family. These classes have no public headers, so ClamAwake resolves them with `NSClassFromString`, dispatches messages through `objc_msgSend`, and casts function pointers according to each method's real ABI (Swift cannot declare extensions on private ObjC classes registered at runtime). The private class family has no destroy API — a virtual display's lifetime equals that of the process that created it, so the engine holds the display with a foreground `--hold` mode.

On the lid side, a `caffeinate -d` display assertion is used (full recipe above). Additionally, if your machine still falls asleep with the lid closed, you need a system-level sleep disable: the `SleepDisabled` flag in `pmset`. In the app, ClamAwake sets it for you: with the gate service installed, through the root service (battery-mode switching/quitting uses the confirmation window); when not installed or unhealthy, through the system admin authorization dialog. The pure CLI `vd-engine` recipe still needs your own `sudo`. `vd-engine doctor` reads this flag and prints the exact command when sleep is not disabled (see [First run (CLI)](#first-run-cli)).

## Troubleshooting

### The machine still sleeps after closing the lid?

You chose "Only when plugged in" and you're on battery — switch to "Never sleep" ("Only when plugged in" cannot prevent lid-close sleep on battery: that's macOS's power policy — clamshell wake requires AC power).

### Engine fails to start (create exits 1)

stderr states the specific cause. The common three:

- 「私有类 CGVirtualDisplay 不存在」("private class CGVirtualDisplay does not exist") — this macOS lacks the private class; ClamAwake cannot work here. Run `vd-engine doctor`; a `private_class` fail confirms it. No recovery action (depends on the OS version).
- 「applySettings: 返回 NO」("applySettings: returned NO") — WindowServer rejected the mode combination. Retry with a common resolution (`1920 1080`, `1512 982`, `1800 1169`).
- 「applySettings 成功但 3s 内没在 CGGetOnlineDisplayList 里看到新屏」("settings applied but the new display didn't appear within 3s") — created but not attached. Retry once; if it still fails, run `vd-engine doctor` and check the `displays` item.

### Mirroring fails (mirror / unmirror exits 1)

- 「内屏/虚拟屏 N 不在线」("internal/virtual display N not online") — the virtual display id is probably stale: after an engine restart the display is a new one and ids change (the old id died with the old process). Re-run `vd-engine list` for current ids.
- 「镜像未生效：CGDisplayMirrorsDisplay(…)=…」("mirror did not take effect") — the configuration was submitted but read-back verification didn't pass within 1s. Retry once; check state any time with `mirror-probe status <id>` (read-only, no side effects).

### The screen resolution got reset (blurry text / oversized UI)

Display topology changes — closing or opening the lid, creating a virtual display — sometimes make macOS reset the built-in display to its default mode (e.g. 1800×1169 → 1512×982). While running, the engine restores the previous mode and writes what it did to a log:

```bash
tail -f ~/Library/Logs/ClamAwake/vd-engine.log
```

A typical line: `检测到分辨率被重置（1800×1169 → 1512×982），已恢复` ("resolution was reset … restored"). When the engine is not performing a display action of its own it only records and never intervenes, so a resolution you change by hand is left alone. The log rotates to `vd-engine.log.1` at 2 MB.

One more phenomenon that is easy to misread as a failure: **when two virtual displays coexist** (say, the ClamAwake app and the DSH plugin each running one, or a display being tested alongside), creating or destroying the other virtual display makes WindowServer re-lay out the display configuration, and this display's current mode may be rewritten along the way (observed: 1800×1169 → 800×600). While mirroring, the picture is driven by the main display, so a rewritten mode on this display does not self-heal on the spot — a mirror slave's mode cannot be set back directly; once it leaves mirroring (lid closed, this display becoming the main one) the guard restores the target mode. So a rewritten mode seen during mirroring is not evidence that the guard is broken.

### A no-sleep session already exists

`vd-engine doctor`'s `keepalive_running` is warn, or `pgrep -x vd-engine` prints something:

- one vd-engine process + one `kya=yes` display + a caffeinate assertion = a running no-sleep session. If you (or a previous session) meant to keep it → reuse it: take the `kya=yes` id from `vd-engine list`, don't create a duplicate.
- To start fresh: `kill -TERM <pid>` (the display dies with the process) → `create` again.
- A `kya=yes` display with no vd-engine process → created by another virtual display tool (e.g. SimpleDisplay): quit that tool, or just use its display.
- Multiple virtual displays can coexist and can mirror the same internal display simultaneously (verified live); ids are independent.

### Auto-stop fired, but the Mac still seems to be draining battery?

Check `gate_service` in `status` first: **service mode (`ready`)** releases the guard automatically on auto-stop (`sleep_guard=off`, `gate_lease=none`, `gate_desired=no`); if `sleep_guard=on` persists, release failed or reconciliation is pending (`shell.log` has `auto-release-failed`, `gate.log` has failure lines) — click "Restore default system sleep" in the menu or run `stop` once more. **Fallback mode (not installed/unavailable/mismatch)** is most likely the leftover guard in battery mode: automatic stop only stops the engine/display/assertion (`status` shows `protecting=no`) and never pops a guard-release auth dialog unattended, so `sleep_guard` may still be `on` — left-click the menu bar icon → "Restore default system sleep" and enter the admin password (or the next manual stop/quit releases it); `pmset -g` should then show `SleepDisabled` 0. Note that low-battery stopping in battery mode is not over-discharge protection.

### Service unhealthy / auto-resume not working?

- `gate_service=not_installed`: service not installed or uninstalled → battery mode uses the admin password; menu "掌闸服务" → "安装掌闸服务（一次授权，之后开关免密）…".
- `gate_service=unavailable` (pin exists but service unreachable/rejected): usually a changed build or only the app copied and re-signed (CDHash mismatch), content/Info.plist modified without re-signing (SecCode validity fails), the service was booted out, or an unpinned client → falls back to the admin password; check `launchctl print system/com.clamawake.gate` and `/Library/Logs/ClamAwakeGate/gate.log` (`pin-invalid`/`self-check-failed`/`client-rejected`); menu "修复掌闸服务（重新授权）…" re-pins (one admin authorization). Probe retries once on `unavailable` (total ≤ ~1.15 s).
- `gate_service=mismatch`: app and pin/daemon protocol versions differ → reinstall the matching version (`install.sh` or rerun install).
- Auto-resume not happening: read `gate_desired` in `status` — `no` means the last session ended with an explicit close/quit/auto-stop/`mode plugged`, or the upgrade/install just finished and root did not confirm auto-resume (first upgrade from 0.3.11, plugged, residual guard, app not running → `resume_desired=0`, `install.sh` deleted the local resume key; start manually; no auto-resume in service mode), `unknown` means state unreadable (fail-closed, `resume-deferred` in `shell.log`), `resume-denied reason=desired-false` means the local resume key was forged/cleared. Details are in [docs/MAINTENANCE.md](docs/MAINTENANCE.md) ("掌闸服务运维与排障").
- Residue first aid / uninstall: `sh install.sh --uninstall` or the menu uninstall; manual first-aid commands are in [docs/MAINTENANCE.md](docs/MAINTENANCE.md).

### Why didn't automatic stop fire?

Check in order: whether `battery_stop` / `thermal_stop` / `countdown` in `status` were turned off; the battery rule only applies on battery power (not on AC); an unavailable battery reading never fires; the countdown is off by default, and after an app restart or keep-alive resume it restarts from entering the running state. A missing notification does not mean nothing stopped — rely on `status` and the `auto-stop` lines in `~/Library/Logs/ClamAwake/shell.log`.

### I clicked start but it says it didn't start / `status` is stopped?

It may have been blocked by preflight: the top of the menu shows "Not started last time: …"; read `last_auto_stop` in `status` and the `start-blocked` line in `shell.log`. In battery mode on battery, if the percentage is already `<=` the threshold or thermal state is already `serious`, no display is created and no authorization is requested (a rejection clears the two-round preview marker, so a later `start` announces again first). Plug in, cool down, or disable the rule and try again. If the keep-alive was already running, repeating `start` is a no-op and does not report "not started".

## Docs

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — product split, gate daemon/lease/protocol/confirmation window, modes and authorization, desired and auto-resume, two-state auto-stop, differences from LidKeep
- [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) — static/build/unit/script/integration (service e2e 1–19), CLI contract, auto-stop four cells, manual acceptance A–N, readings, what may not be claimed
- [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) — build chain, version/protocol gate, runtime signing and CDHash, `install.sh`/menu install, uninstall/rollback, release steps and release status
- [docs/MAINTENANCE.md](docs/MAINTENANCE.md) — dev environment, test-hook double gate, gate service ops and troubleshooting, version bumps, historical pitfalls
- [SECURITY.md](SECURITY.md) — two-state permission model, CDHash lock and ad-hoc residual risk, trust boundary, test gate, vulnerability reporting
- [HANDOFF.md](HANDOFF.md) — long-lived project context and per-version history

## Acknowledgments

- [pasky/hidpi-mirror](https://github.com/pasky/hidpi-mirror)
- [xtongs/mirrorscreen](https://github.com/xtongs/mirrorscreen)

Both are MIT-licensed and served as reference implementations for building virtual displays — only the calling shapes of the private APIs were studied, no code was reused.

## License

[GPL-3.0](LICENSE)

## Support

If ClamAwake has been useful to you, buy the author a coffee: [Aifadian](https://afdian.net/a/blackcatbon)

## Maintainer

ClamAwake is maintained by @zhangweijian97.
