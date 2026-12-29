# 开发与维护

> 面向维护者。适用版本 0.4.0（2026-12-29，开关免密 B）。用户安装见 [README](../README.md)，机制见 [ARCHITECTURE.md](ARCHITECTURE.md)，验收见 [ACCEPTANCE.md](ACCEPTANCE.md)，发版见 [DISTRIBUTION.md](DISTRIBUTION.md)，安全边界见 [SECURITY.md](../SECURITY.md)。

## 1. 环境

- macOS 14+（`LSMinimumSystemVersion=14.0`；本机验证机为 Apple Silicon 16 寸 MacBook Pro）；
- Xcode Command Line Tools（`swiftc`、`swift build/test`、`codesign`、`hdiutil`）；无第三方依赖，不需要 Xcode 工程或网络（`install.sh` 下载除外）；
- 仓库结构：`src/`（引擎/镜像工具）、`shell/`（SwiftPM 菜单栏壳 + 掌闸 daemon/库 + 测试）、`shell/Resources/Gate/gate-service.sh`（root 事务脚本，构建时拷入 App）、`scripts/`（构建/打包/安装）、`docs/`（本组文档）、`skills/clamawake/SKILL.md`（智能体技能形态）、`设计/`（历史实施单与设计单）、`调查/`（调研）、`评审记录/`（独立评审记录）、`deploy/`（已退役的 launchd plist；**掌闸服务的 LaunchDaemon plist 由 `gate-service.sh` 运行时生成，不在仓库 deploy 里**）。

`shell/` 的 SwiftPM 目标（`shell/Package.swift`）：`ClamAwakeGateCore`（协议/requirement/路径常量）、`ClamAwakeGateService`（租约账本/状态存储/pmset/daemon 库）、`ClamAwakeGate`（生产 daemon 入口）、`ClamAwake`（壳）、`ClamAwakeGateTestHost`（仅测试用宿主，不入 App/DMG）、测试目标 `ClamAwakeTests` 与 `ClamAwakeGateTests`。

## 2. 构建与测试命令

```sh
swift build --package-path shell                  # 快速编译（debug；含 daemon 与测试宿主）
scripts/build-app.sh                              # 完整构建 dist/ClamAwake.app（版本/协议闸 → release 构建 → 引擎 → Gate payload → runtime 签名 → 自检/打印 CDHash）
scripts/make-dmg.sh                               # 先重跑 build-app.sh 再打 dist/ClamAwake.dmg（核对 DMG 内 App 的 Gate payload/签名；CDHash 比对见 ACCEPTANCE §1）
swift test --package-path shell                   # 单测：202/202（ClamAwakeTests 105 + ClamAwakeGateTests 97；评审修复后）
bash shell/Tests/Integration/auto-stop-e2e.sh     # 自动停止集成测试（回退模式；假引擎；先 build-app；本机读数 98 PASS / 0 FAIL）
bash shell/Tests/Integration/gate-install-test.sh # 安装/换装/卸载脚本测试（--test-root 假系统目录；572 PASS / 0 FAIL）
bash shell/Tests/Integration/gate-service-e2e.sh  # 掌闸服务集成 e2e（真 XPC 验签 + 测试 host + 假闸 + 假引擎；场景 1–21；1016 PASS / 0 FAIL；须单实例运行）
dist/ClamAwake.app/Contents/MacOS/ClamAwake --selftest   # 引擎宿主回归：建屏→停屏（生产空闲时跑）
```

- **测试运行注意（不可并发）**：`gate-service-e2e.sh` 与 `auto-stop-e2e.sh` **不可并发运行**——测试 defaults 域固定（`com.clamawake.app.e2e.gate` / `com.clamawake.app.e2e`，ControlAuth 标记/清理互踩），且 e2e 清理执行全局 `pkill -KILL -x ClamAwakeGateTestHost`，多实例并发会互踩产生假 FAIL（复评实测 3 实例并发时场景 3 出现 4 项假 FAIL、实际非产品回归）。**须确认本机无其他 e2e 实例，单实例串行运行**；e2e 脚本已实现共用单实例锁 `/tmp/clamawake-gate-e2e.lock`（mkdir 原子锁+pid、陈旧锁自动清、trap 释放；第二实例 ABORT「另有 e2e 运行中，勿并发」；评审复评 Minor-3），仍建议串行。15:00 最终构建单实例全量复跑：e2e 1016/0（15:17，`/tmp/clamawake-e2e-final5.log`）、auto-stop 98/0（`/tmp/clamawake-autostop-final5.log`）。
- **服务 e2e 前置**：先 `scripts/build-app.sh`（测试脚本会拷 `dist/ClamAwake.app` 到临时目录、改 bundle id 并重签，同时构建/签名 `ClamAwakeGateTestHost`）。装置用临时目录 + 测试 Mach 服务名 + 用户域（gui）LaunchAgent + 假闸文件 + 临时 pin/state/log + **`GateTestSupport/fake-engine.sh` 假引擎**，**不碰生产 `/Applications`、系统域 launchd、真实 pmset**；测试前后核对真实 `pmset -g`、生产 pid、`/Applications` hash/mtime、`/Library` 无新增、系统域无 `com.clamawake.gate`、gui 域无测试 job。当前生产 `SleepDisabled=1` 时也能跑（不依赖真实闸为 0）。细节与读数见 [ACCEPTANCE.md](ACCEPTANCE.md)。
- **脚本测试**（`gate-install-test.sh`）：用 `$TMP/root` + 假 `launchctl`/`pmset`/`osascript` 桩 + 真实 App 副本/真实 `codesign`，非 root 下经 `gate-service.sh --test-root` 覆盖 install/replace/uninstall/verify 与 `install.sh` 两拍/取消/失败/恢复分支；**不碰真实 `/Library` 与系统域**。
- 集成测试隔离：`auto-stop-e2e.sh` 用 `dist/ClamAwake.app` 的临时副本（bundle id `com.clamawake.app.e2e`）、独立控制端口（`CLAMAWAKE_TEST_PORT`）、假闸（`CLAMAWAKE_TEST_SLEEP_GUARD=off` 默认）、**假引擎**（`CLAMAWAKE_TEST_ENGINE_PATH` 指 `GateTestSupport/fake-engine.sh` + `CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING=1`）与临时日志目录，可与正在运行的生产 app 并存，不会给生产端口发命令。结束清理临时目录与测试 defaults 域。测试不触发真实 pmset 授权窗。**全部自动化集成使用假引擎：不启动真实 `vd-engine`、不建虚拟屏、不调 CoreGraphics/WindowServer**；真实 vd-engine 建屏/`--mirror-main` 归实机验收。测试 App 若起真实 `vd-engine` 并与生产虚拟屏并存，可能触发 macOS ColorSync/WindowServer 泄漏卡死（本次测试期间触发过一次、重启恢复）——**自动化禁止创建真实虚拟屏**，实机虚拟屏测试只在用户在场、无生产虚拟屏或可重启的时段做。

## 3. 测试钩子：`CLAMAWAKE_TEST_*` 四条件门禁（评审 C-1 修复后）

**统一门禁（代码签名身份绑定）**：全部 `CLAMAWAKE_TEST_*` 仅当以下四条同时成立才生效——(a) `CLAMAWAKE_TEST_PORT` 非空；(b) `Bundle.main.bundleIdentifier` **非 nil** 且 ≠ `com.clamawake.app`；(c) 本进程代码签名 identifier（`SecCodeCopySelf` → `kSecCodeInfoIdentifier`）**等于** `Bundle.main.bundleIdentifier`；(d) 代码签名 identifier ≠ `com.clamawake.app`。**生产构建（含 symlink/裸路径启动 → bundle id=nil）不激活任何钩子**；测试副本改 bundle id 并重签 runtime（codeID == bundleID）才生效；改 Info.plist 不重签（codeID=生产 id）不生效。实现：`GatePolicy.swift` 的 `TestEnvironment.evaluate(port:bundleID:codeID:)`（纯函数）+ `TestEnvironment.active`（启动时单次求值）；所有读取点统一经 `TestEnvironment.value(_:)`，禁止裸读 `ProcessInfo.environment`。`GateEnvironmentTests` 逐变量核对。**不要写进 LaunchAgent、wrapper 或用户环境；生产安装环境不要设置。**

| 变量 | 作用 |
|---|---|
| `CLAMAWAKE_TEST_PORT=<端口名>` | 覆盖控制通道 `CFMessagePort` 端口（**同时是测试实例标记**；生产 id 下忽略 → 生产端口/生产钩子全关） |
| `CLAMAWAKE_TEST_SLEEP_GUARD=on|off` | **假闸**（回退执行器用）：只改内存态并同步回调，不读写真实 `pmset`、不弹 `osascript`；用于回退模式测试 |
| `CLAMAWAKE_TEST_BATTERY_PERCENT=<0-100>` | 覆盖电量百分比读数（越界夹到 0–100；非整数忽略） |
| `CLAMAWAKE_TEST_ON_BATTERY=1|0`（也接受 `true`/`false`） | 覆盖是否用电池；空串/非法按未设 |
| `CLAMAWAKE_TEST_THERMAL=nominal/fair/serious/critical` | 覆盖热压力等级；非法值忽略走真实读数 |
| `CLAMAWAKE_TEST_LOG_DIR=<目录>` | 把 `shell.log` 改写到该目录 |
| `CLAMAWAKE_TEST_ENGINE_PATH=<路径>` | 测试下优先于 App 内 bundled 引擎（`engineURL()` 先读该 env；生产 id 下不生效）；裸二进制跑 `--selftest` 时亦用它指引擎 |
| `CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING=1|on|true|yes` | **测试假引擎模式**（集成测试用）：须同时显式设置 `CLAMAWAKE_TEST_ENGINE_PATH` 指到 `GateTestSupport/fake-engine.sh`（缺路径即 `phase=failed`，**绝不回退 bundled 真实 vd-engine**）；启动 stub 后直接进入 running，不调 CoreGraphics、不建虚拟屏；仅四条件门禁生效，生产恒 false |
| `CLAMAWAKE_TEST_GATE_SERVICE=<服务名>` | 测试 Mach 服务名（替代 `com.clamawake.gate`）；设置后客户端连接用用户域（不传 `.privileged`），生产不设即 `.privileged` |
| `CLAMAWAKE_TEST_GATE_PIN=<路径>` | 测试 pin 路径（替代生产 pin；同时跳过生产 plist 检查） |
| `CLAMAWAKE_TEST_GATE_FILE=<路径>` | 假闸文件：`actualGate` 从该文件读（替代 `pmset -g`）；测试 host 的假 pmset 写同一文件 |
| `CLAMAWAKE_TEST_GATE_CONFIRM=allow|cancel|timeout` | 确认窗自动应答（仍走同一结果/日志/状态机分支） |

（`TestEnvironment.Key.all` 共 **12** 个变量：PORT / SLEEP_GUARD / LOG_DIR / BATTERY_PERCENT / ON_BATTERY / THERMAL / ENGINE_PATH / ENGINE_FAKE_RUNNING / GATE_SERVICE / GATE_PIN / GATE_FILE / GATE_CONFIRM；`GateEnvironmentTests` 逐项核对。假引擎 stub 位于 `shell/Tests/Integration/GateTestSupport/fake-engine.sh`：忽略参数、常驻、SIGTERM/SIGINT 干净退出。）

- **测试 host**：`ClamAwakeGateTestHost` 用显式命令行参数（`--service-name --pin --state-dir --gate-file --log` 等），不读生产路径/环境变量；生产 daemon (`ClamAwakeGate`) 只认 `GatePaths` 固定路径，**不读任何环境变量**。测试 host 不入 App/DMG。
- **验签不跳过**：测试 pin 写测试 App（改 bundle id 重签后的 CDHash）与测试 host 的 CDHash；未钉客户端会被真实 requirement 拒绝（e2e 场景 12）。没有「跳过验签」开关。**测试副本必须按默认方式重签**（让代码签名 identifier == 测试 bundle id）；只改 Info.plist 不重签或 symlink 启动真构建都不会激活测试钩子（评审 C-1）。
- **`install.sh` 测试接缝**（仅 `gate-install-test.sh` 用）：`CLAWAKE_INSTALL_APP`（已安装 App 路径，默认 `/Applications/ClamAwake.app`）、`CLAWAKE_SYSTEM_ROOT`（把 `/Library` 查重映射到测试根）。`gate-service.sh --test-root <dir>` **仅非 root 可用**（root 下拒绝）把系统路径映射到 `<dir>/Library/...` 并走 `<dir>/bin/` 的桩；生产调用永不传。
- 约定：这些变量是测试接缝，不是用户配置；文档与报错不要引导用户设置。新增注入点须保持「四条件门禁 + 统一读取点」并补单测。假闸/假引擎只用于机制测试，不能替代真机 pmset 授权窗/残留闸/真实 vd-engine 建屏验收。

## 4. 掌闸服务运维与排障（0.4.0）

### 4.1 文件、权限与读数

| 路径 | 内容 | 属主/权限 |
|---|---|---|
| `/Library/PrivilegedHelperTools/com.clamawake.gate` | daemon 二进制（ad-hoc + runtime，identifier `com.clamawake.gate`） | root:wheel 755 |
| `/Library/LaunchDaemons/com.clamawake.gate.plist` | LaunchDaemon（`RunAtLoad=true`、`KeepAlive{SuccessfulExit:false}`、`MachServices`、`ExitTimeOut=10`、stdio 日志路径） | root:wheel 644 |
| `/Library/Application Support/ClamAwakeGate/pin.plist` | 身份钉（`protocol_version`、`client_identifier`/`client_cdhash`、`daemon_identifier`/`daemon_cdhash`、版本/安装审计） | root:wheel 644（目录 755） |
| `/Library/Application Support/ClamAwakeGate/state.plist` | `gate_owned`（服务是否持有闸）、`desired`（自动恢复授权）、`updated_at` | root:wheel 644（daemon 写；安装器初始化） |
| `/Library/Logs/ClamAwakeGate/gate.log` | daemon 事件日志（ISO8601 + 单行 `key=value`；只追加，**当前不轮转**） | root:wheel 644（目录 755） |
| `/Library/Logs/ClamAwakeGate/stdio.log` | launchd 捕获的 stdout/stderr（崩溃输出） | root:wheel 644（目录 755） |
| `~/Library/Logs/ClamAwake/shell.log` | App 事件日志（auto-stop/start-blocked/gate-*/resume-*；只追加，当前不轮转） | 当前用户 |
| `~/Library/Logs/ClamAwake/vd-engine.log` | 引擎分辨率守护日志（超 2MB 轮转 `.1`） | 当前用户 |

常用读数命令（多数只读；`sudo` 仅急救时用）：

```sh
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status | grep -E 'protecting|sleep_guard|mode|gate_'
launchctl print system/com.clamawake.gate | head -40          # daemon 状态/pid/日志路径
tail -n 50 /Library/Logs/ClamAwakeGate/gate.log
tail -n 30 ~/Library/Logs/ClamAwake/shell.log | grep -E 'gate-|resume-|auto-'
/usr/libexec/PlistBuddy -c 'Print :desired' '/Library/Application Support/ClamAwakeGate/state.plist'
/usr/libexec/PlistBuddy -c 'Print :gate_owned' '/Library/Application Support/ClamAwakeGate/state.plist'
/usr/libexec/PlistBuddy -c 'Print :client_cdhash' '/Library/Application Support/ClamAwakeGate/pin.plist'
pmset -g | grep -i SleepDisabled
pgrep -lf com.clamawake.gate                                  # 活动 daemon（空闲退出后无进程是正常的）
```

### 4.2 常见问题

- **`gate_service=unavailable`**（有 pin 但服务不可达/被拒）：pin 与当前 App CDHash 不匹配（部分升级/手工只拷 App 重签后/换了构建）、**改了内容/Info.plist 未重签（SecCode 有效性/资源封条校验失败）**、daemon 未启动或被 bootout、listener 拒绝（未钉客户端）、协议/自检失败。动作：看 `launchctl print system/com.clamawake.gate` 与 `gate.log`（`pin-invalid`/`self-check-failed`/`client-rejected`）；菜单「掌闸服务」→「修复掌闸服务（重新授权）…」重钉（一次管理员授权）；或重跑 `install.sh`。**期间电池档自动回退管理员密码路径**，不阻塞使用。入口探测对 `unavailable` 短重试一次（总 ≤ ~1.15s，评审 M-3）。
- **`gate_service=mismatch`**（pin/回复协议 ≠ App 的 `GateProtocol.version`）：App 与 daemon/pin 来自不同版本；装回匹配版本（`install.sh` 重装或重跑安装）。同样回退密码路径。
- **`gate_service=not_installed`**：未装服务或已卸载；电池档走 0.3.11 密码路径；菜单给安装入口。
- **自动恢复不生效**：先看 `status` 的 `gate_desired`（`yes`/`no`/`unknown`）与本地提示键 `defaults read com.clamawake.app resumeKeepAliveOnLaunch`。服务模式自动恢复**只认 root `desired=true`**（本地键只是提示），且 **`.resume` 在真正 hold 前会再读一次 desired 并核对票据（mode/路径）**（评审 C-2）：正常 `quit`/`stop`/自动停止/`mode plugged` 后 desired=false → 重启不自动恢复属设计（需手动 start）；**升级/安装**后旧 root state 不满足「有效且 desired=true 且 gate_owned=true」→ `resume_desired=0`，`install.sh` 删除本地 resume 键、不自动恢复（旧 0.3.11 首次升级、plugged、残留闸、App 未运行均如此）——属设计（安全优先，评审 I-2），需手动开启；`resume-denied reason=desired-false` 表示本地键被伪造/被清，`resume-denied reason=mode-changed|service-changed|no-ticket` 表示票据不匹配被拒并回滚；`gate_desired=unknown`（state 读不到）→ fail-closed（`resume-deferred reason=desired-unknown`）。`unavailable`/`mismatch` 时回退模式沿用本地键+osascript（但升级后本地键被删，同样不自动恢复）。
- **残留闸（`protecting=no` 且 `sleep_guard=on`）**：回退模式自动停止/崩溃/撤闸取消会留下；服务模式只在 release 失败/对账失败等异常时留。恢复出口：菜单「恢复系统睡眠默认」（服务模式发 release 确保 0 并清 desired；回退模式弹密码窗）；或再 `stop` 一次（服务模式确认窗 / 回退密码窗）；或手工急救（§4.3）。看 `shell.log` 的 `auto-release-failed`/`gate-lease-lost`、`gate.log` 的 `release … result=failed`/`reconcile-failed`。
- **`gate_desired=yes` 但重启未自动恢复**：确认本地 `resumeKeepAliveOnLaunch` 为 true（若之前被清过需手动开启一次；**升级/安装时若 root 输出 `resume_desired=0`，本地键已被删**）；确认没有预检拒开（`last_auto_stop`/`start-blocked`）；确认无 `resume-denied reason=mode-changed|service-changed|no-ticket`（票据不匹配被拒并回滚，需从正常入口手动开启）；确认服务 ready、`gate_pending=` 为空后再判；`open -b com.clamawake.app` 拉起或 CLI `status` 拉起均走同一启动恢复。
- **daemon 崩溃/被杀**：launchd 自动重启并做启动对账（`gate.log` 有 `reconcile` 行；闸短暂 0、desired 保留）；App 4s 内重连（`gate-lease-restored`）或失败回滚（`gate-lease-lost action=rollback`）。`interruptionHandler` 与 `invalidationHandler` 同走失效处理（daemon 被 `kill -9` 后 launchd 快速重启可能只触发 interruption）；**重连期间 CLI `stop`/`mode`/`quit` 确认被取消不会终止重连**（重连继续恢复租约；评审 I-1）。反复崩溃查 `stdio.log` 与 pin/权限；`launchctl bootout` 停掉后 App 会回滚保活。
- **重钉后旧 App 不让连**：预期——旧构建重签后 CDHash 变了；用新构建的 App；重跑 `install.sh` 或菜单修复即可。
- **升级后没有自动恢复保活 / plugged 没恢复**：属评审 I-2 后的设计——root 只认旧 root state「有效且 desired=true 且 gate_owned=true」；旧 0.3.11 首次升级无 state、plugged 保活、残留闸、App 未运行、state 损坏 → `resume_desired=0`，`install.sh` 已删本地 resume 键；请用户手动开启（菜单点击或 CLI 两拍 + 确认窗）。`install.sh` 输出的 `gate_install=ok … resume_desired=0|1` 可判读。
- **与 LidKeep/手工 pmset 并用后闸状态跳变**：`pmset -a disablesleep` 是独占资源；移除另一方，再用菜单出口/`stop`/`install.sh --uninstall` 把状态收敛。

### 4.3 卸载与手工急救

```sh
# 正常卸载（两拍 + 一次管理员授权；会先撤闸并停止 ClamAwake）:
sh install.sh --uninstall
# 或菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」

# 手工急救（需管理员；仅在正常卸载不可用时）：
sudo launchctl bootout system/com.clamawake.gate 2>/dev/null || true
sudo rm -f /Library/LaunchDaemons/com.clamawake.gate.plist /Library/PrivilegedHelperTools/com.clamawake.gate
sudo rm -rf '/Library/Application Support/ClamAwakeGate' /Library/Logs/ClamAwakeGate
sudo pmset -a disablesleep 0
# 核对：launchctl print system/com.clamawake.gate 失败；系统 SleepDisabled=0
```

- `install.sh --uninstall` 走固定内联 root 命令（不执行 App 内 `gate-service.sh`），并核对关键路径已删、`SleepDisabled=0`、无残留 job/进程（评审 I-3/M-4）；菜单卸载/修复仍会经管理员授权执行 App 内 `gate-service.sh`（I-3 残余风险，见 [SECURITY.md](../SECURITY.md) §2）。
- 手工急救前先停掉 ClamAwake 保活（否则 App 仍可能经旧连接/重连再拉闸）；删完让 App 刷新探测会落回 `not_installed`。
- **把 App 拖废纸篓不会删 `/Library` 服务文件**；卸载 App 前先卸载掌闸服务。
- 卸载服务不删 `~/Library/Logs/ClamAwake/shell.log` 与 UserDefaults（App 未卸载）。

## 5. 版本 bump 规则

- 发版或构建新产品版本前同步六处：`src/vd-engine.swift` 的 `engineVersion`；`scripts/build-app.sh` 的 `APP_VERSION` 与 `BUNDLE_VERSION`；`shell/Sources/ClamAwake/ClamAwakeApp.swift` 菜单版本文字；`GateProtocol.serviceVersion`；`gate-service.sh` 的 `APP_VERSION` 与 `BUNDLE_VERSION`；线协议 `GateProtocol.version` / `gate-service.sh PROTOCOL_VERSION`（仅协议变更时）。
- `build-app.sh` 版本闸强制 `APP_VERSION == engineVersion`、`GateProtocol.serviceVersion == APP_VERSION`、菜单文字 == `APP_VERSION`、`GateProtocol.version == gate-service.sh PROTOCOL_VERSION` 且 `gate-service.sh` 的 `APP_VERSION` 同值；不一致即中止。`CFBundleVersion`、`gate-service.sh` 的 `BUNDLE_VERSION` 由构建自检/安装校验体现，人工 bump 时一并改（`docs/ACCEPTANCE.md` §1 有读数命令）。
- 引擎版本是应用与 `dsh-clamawake` 插件跨通道对账的机器读数（`vd-engine version`）；插件内引擎随插件发版同步，见 `dsh-clamawake/HANDOFF.md`。
- 当前工作树 0.4.0 已 bump（`0.4.0` / `CFBundleVersion 12` / 协议 `1`）；已本地换装 0.4.0（2026-12-29 15:21）、掌闸服务已安装运行；未 push、未发版（发版待用户决定）。实机验收记录见 [ACCEPTANCE.md](ACCEPTANCE.md) §6。

## 6. 已退役：deploy plist

- `deploy/com.clamawake.vd-engine.plist` 是 2026-11-08 launchd 常驻方案的旧副本，**已退役**：0.4.0 之前的产品形态为「app 自带登录项 `SMAppService.mainApp` + `resumeKeepAliveOnLaunch` + `CFMessagePort` 控制通道」。
- **0.4.0 的掌闸服务是另一回事**：`com.clamawake.gate` LaunchDaemon 由 `gate-service.sh` 在管理员授权下安装到 `/Library/LaunchDaemons/`（root 服务，面向前台 App 的闸写入）；它不拉起 `vd-engine`，与这份退役的引擎 plist 无关。不要把 `deploy/com.clamawake.vd-engine.plist` 装到 `~/Library/LaunchAgents/` 或 `launchctl bootstrap`——那会拉起旧引擎并与 app 争同一虚拟屏。
- 原文保留供历史查证；若将来回到 launchd 引擎形态，先关 app 侧保活并更新 `ProgramArguments` 到当前引擎。

## 7. 历史坑索引（详见 HANDOFF.md）

- 显示/引擎：建屏前模式读数污染进程缓存（v0.3.1→v0.3.3 修）；镜像 slave 档位不能直接设；两块虚拟屏并存时档位被重排改写；`--hidpi` 使合盖态 WindowServer 满核，0.3.9 起固定非 HiDPI 1800×1169（`HANDOFF.md` 画布降档段）。
- 授权/退出（0.3.x）：闸随保活生灭（0.3.8 语义回退）；两拍标记必须写 int（float 被 `defaults read` 成科学计数法）；授权飞行中 `status` 是快照；CLI `quit` 排主队列会自死锁、SIGTERM 被饿死（0.3.10 修，terminate 排 `RunLoop.main.perform` + 10s 兜底）；退出收尾期间 phase 沿不再撤闸；退出收尾不清 `resumeKeepAliveOnLaunch`（只有 `finishStop()` 清 false）；预检拒开清两拍标记、不写也不清 resume 键；运行中/启动中 `start` 幂等空操作。
- 掌闸服务（0.4.0）：**本地 `resumeKeepAliveOnLaunch`/`keepAliveMode` 不是开闸授权**——启动恢复/重连/adopt 必须现读 daemon `state.desired`；结束类路径一律显式 release（含无闸时的 release-sweep）清 desired；安装/换装由 root 自读旧 state 与实际 pmset 计算 `resume_desired`（仅旧 state 有效且 desired=true 且 gate_owned=true；`--was-gate-on`/`--desired`/`--resume-desired` 已退役为兼容参数；旧 0.3.11 首次升级/plugged/残留闸/App 未运行→0，安全优先；`resume_desired=0` 时 install.sh 删本地 resume 键、不自动恢复）；`desired=false` 的伪造 resume 被清键拒开（`resume-denied`）。**测试服务名的连接域**：`.privileged` 只查 system 域，gui 域 LaunchAgent 测试服务会 lookup error 3——只在设置 `CLAMAWAKE_TEST_GATE_SERVICE` 时用用户域连接，生产仍 `.privileged`。**DMG 与 App 重建顺序**：CFBundle/CDHash 随构建变；改了代码重跑 `build-app.sh` 后必须重跑 `make-dmg.sh`，否则 DMG 里是旧 App（12-29 实证：首轮 e2e 期间出现多次 DMG 与 dist 不一致，旧 DMG/旧构建均作废；复评后最终 **15:00** 重建的 DMG 内 App/daemon == dist：App `365d0487d913bb85f3ce416a579274e212d43817`、daemon `1edf5651ff46899ac8f1c9038dd4397a61375073`；旧 `476303c4…`/`f5c121b9…` 仅历史注记）。**测试钩子统一门禁**：`CLAMAWAKE_TEST_*` 四条件（测试签名副本：TEST_PORT 已设 + bundle id 非 nil/非生产 + 代码签名 identifier == bundle id 且 ≠ 生产），禁止裸读 env；`install.sh` 的 `CLAWAKE_*` 接缝与 `gate-service.sh --test-root` 不进生产。**daemon 被 kill -9 后的租约失效**：launchd 快速重启只触发 `interruptionHandler`、不触发 `invalidationHandler`——客户端必须两种回调同走 `leaseConnectionInvalidated`，否则租约不判失效、不重连/不回滚（e2e 场景 11/19 实证，修复前 FAIL、修复后全绿）。**独立评审修复（2026-12-29 下午）**：C-1 测试钩子改四条件代码签名绑定（symlink/裸路径/改 Info.plist 不重签均不生效）；C-2 `.resume` 票据 + hold 前现读 desired / 重试重评；I-1 重连期间 CLI 取消不终止重连；I-2 升级自动恢复改由 root 自读旧 state（不再采信 status/参数）；I-3 root 暂存+复验、卸载改固定内联；I-4 安装/升级/卸载清残留闸并核 `SleepDisabled=0`；M-1 toggle source、M-2 两拍去通配、M-3 probe 重试、M-5 复验 preflight/更新 gate_desired。详见评审记录与 HANDOFF。**实机观察（2026-12-29 15:21–15:26，已换装 0.4.0）**：`kill -9` App 后 daemon 撤闸 ≤0.25s、desired 保留、清理后重启自动恢复；但 **SIGKILL App 后子进程 `vd-engine`/`caffeinate` 为孤儿**（本次手工清理；后续卡「崩溃后孤儿 vd-engine/caffeinate 清理」）；装机后首次 `status` 曾 `gate_service=unavailable`（冷启动竞态；空闲退出后冷启动 0.56s 正常）。**复评（2026-12-29 14:48–15:12）**：spec ✅ 通过（附发布前条件）/ 质量 approved；新增 Critical 0 / Important 0；新增 Minor 3 + 测试观察 1 记 ledger（`.defer` 重试不触发→仍 fail-closed；in-app verify 原路径 hash→safe-fail；测试装置并发互踩→单实例锁；in-app 安装先清闸属旧 §6.5 行为变化）；AgentReadme.swift 14:55 同步（`readme` 76 行，三面 grep 已重跑）。**测试运行不可并发**：见 §2。**自动化用假引擎**：`CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` + `GateTestSupport/fake-engine.sh`（见 §3），不启动真实 `vd-engine`/不建虚拟屏；测试 App 起真实 `vd-engine`/`--mirror-main` 与生产虚拟屏并存可能触发 macOS ColorSync/WindowServer 泄漏卡死（本次测试期间触发一次、重启恢复）——自动化禁止建真实虚拟屏，实机虚拟屏测试只在用户在场、无生产虚拟屏或可重启时段做。
- 构建/分发：`install.sh` 无参数在未发新版时会装回 latest 旧版（测试传本地 DMG）；`build-app.sh` 版本闸；无参数启动构建产物会起第二实例挂住冒烟（用 `__usage_probe__` 等假命令）；ad-hoc 首次需右键，不要 `xattr -d`；ad-hoc 授权无法密码学绑定载荷的残余风险写进 SECURITY/DISTRIBUTION。
- 测试：集成测试用独立 bundle id/端口/假闸/用户域 LaunchAgent 后可与生产 app 并存；不碰 `/Library` 与系统域；运行前后核对真实 `pmset -g`、生产 pid、`/Applications` hash/mtime 不变。

## 8. 文档索引

| 文档 | 内容 |
|---|---|
| [README.md](../README.md) / [README.en.md](../README.en.md) | 用户门面、掌闸服务与安装、CLI、自动停止、For AI agents、排障 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 分工、daemon/租约/协议/确认窗、两档与授权、desired 与自动恢复、自动停止双态、与 LidKeep 差异 |
| [ACCEPTANCE.md](ACCEPTANCE.md) | 静态/构建/单测/脚本/集成（含服务 e2e 1–19）、实机验收 A–N、读数位、不能声称项 |
| [DISTRIBUTION.md](DISTRIBUTION.md) | 构建链、版本/协议闸、runtime 签名与 CDHash、`install.sh`/菜单安装、卸载回滚、发版步骤与发布状态 |
| [SECURITY.md](../SECURITY.md) | 权限模型双态、CDHash 锁定与 ad-hoc 残余风险、信任边界、测试门禁、漏洞报告 |
| [HANDOFF.md](../HANDOFF.md) | 项目长期上下文与逐版历史、机制认知底座 |
| [skills/clamawake/SKILL.md](../skills/clamawake/SKILL.md) | 智能体技能形态（与 README agent 节、`readme` 同向） |
| `设计/`、`调查/`、`评审记录/` | 实施单/设计单、调研、独立评审（历史过程材料；日期前缀命名） |
