# 验收说明

> **换场现场（2026-12-29 16:25，最新，先读）**：0.4.0 已装（15:21）；免密开关/崩溃撤闸/自动恢复 15:21–15:26 实测过 B/D/G。16:12 第二次重启后：① 登录自动恢复遇掌闸服务冷启动，退回管理员密码窗（被取消）→ 保活未开（**goal-0c75e0**）；② 手动免密 start 后既有「虚拟屏 × ColorSync」泄漏再触发（根因：`src/vd-engine.swift:228` 随机 serial → ICC 累计 228 个；重启不清文件）。**当前现场（16:25）**：ClamAwake 已停（phase=stopped、protecting=no、SleepDisabled=0、state desired=false、本地 resume 键已删）；ColorSync 仍约 15–20% CPU，待修复后的最后重启清理。下一场主卡 **goal-9aba91**（稳定 serial 实验/修改 + 清理旧 ICC + 同批修 goal-0c75e0 → 0.4.1 → 最后重启验证）；**本文件 15:21–15:26 的「当前 protecting=yes/display 7」由本现场取代**，其余 §6 记录仍是当时实测。详见 HANDOFF 顶部「换场现场」。

> 适用版本：0.4.0（2026-12-29，开关免密 B：root 掌闸服务 + 自动恢复授权收归 root state + 测试钩子四条件代码签名门禁；**含独立评审 C-1/C-2/I-1..I-5 与 Minor 修复**）。**状态**：代码/脚本/测试/文档工作树；**已本地换装 0.4.0（2026-12-29 15:21，`sh scripts/install.sh dist/ClamAwake.dmg` 两拍 + 一次管理员授权）**——`/Applications/ClamAwake.app` 0.4.0(12)、CDHash `365d0487…`、runtime；掌闸服务已安装并运行（`/Library/PrivilegedHelperTools/com.clamawake.gate` root:wheel 755、`/Library/LaunchDaemons/com.clamawake.gate.plist` root:wheel 644 `RunAtLoad=true`、pin/state 落盘、`launchctl print system/com.clamawake.gate` 可见）；**未 push、未 tag、未发 Release**。实机验收部分完成（2026-12-29 15:21–15:26）：**B 升级安装、D AI 两拍 + 确认窗允许路径、G App 被杀自动撤闸 + desired 自动恢复** 已过；**C/E/F/H/I/J/K/L/M/N 与真窗取消/超时仍待点验**（详见 §6）。本文把「可重复检查的读数」「已跑的自动化」「已实机确认」「仍待实机确认」分开写；**未跑完的不得写成已验证**。评审（`评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`）发现 Critical 2（C-1/C-2）+ Important 5（I-1..I-5）+ Minor 6 已由实施修复，**独立复评（评审记录「复评（修复后）」2026-12-29 14:48–15:12）已通过**：spec ✅ 通过（附发布前条件）/ 质量 approved；新增 Critical 0 / Important 0；上轮 C-1/C-2/I-1..I-5/M-1..M-6 全关闭；新增 Minor 3 + 测试观察 1（ledger 见评审记录复评-4）。**最终构建（15:00 重建）**：App CDHash `365d0487d913bb85f3ce416a579274e212d43817`、daemon `1edf5651ff46899ac8f1c9038dd4397a61375073`；DMG 15:00 重建、VALID、DMG 内 == dist。计数：`swift test` **202/202**（App 105 + Gate 97）、`gate-install-test.sh` **572/572**（含 prompt_text 新断言）、`gate-service-e2e.sh`（假引擎）**1016 PASS / 0 FAIL（场景 1–21，单实例；15:00 最终构建单实例全量复跑 1016/0，`/tmp/clamawake-e2e-final5.log` 15:17）**、`auto-stop-e2e.sh` **98/0**（`/tmp/clamawake-autostop-final5.log`）；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效（mkdir 原子锁+pid、陈旧锁自动清、trap 释放；并发 ABORT）。**实机验收（2026-12-29 15:21–15:26，用户在场）部分完成：B/D/G 已实测（已本地换装 0.4.0）；C/E/F/H/I/J/K/L/M/N 与真窗取消/超时待点验；未 push、未 tag、未发 Release（发版待用户决定）**。

## 1. 静态与构建验收

```sh
cd <仓库根>
# 版本六处（当前应为 0.4.0 / 12 / 协议 1）：
grep -m1 'let engineVersion' src/vd-engine.swift                        # 0.4.0
grep -nE 'APP_VERSION=|BUNDLE_VERSION=|CFBundleVersion|string>12<' scripts/build-app.sh
grep -n 'ClamAwake v\|ClamAwake version' shell/Sources/ClamAwake/ClamAwakeApp.swift   # ClamAwake v0.4.0
grep -nE 'serviceVersion|static let version' shell/Sources/ClamAwakeGateCore/GateProtocol.swift
grep -nE '^APP_VERSION=|^BUNDLE_VERSION=|^PROTOCOL_VERSION=' shell/Resources/Gate/gate-service.sh

# 构建（版本/协议闸 → release 构建 → 引擎 → payload → runtime 签名 → 自检并打印 CDHash）：
scripts/build-app.sh                 # → dist/ClamAwake.app；输出 APP_CDHASH / DAEMON_CDHASH
scripts/make-dmg.sh                  # 重新打包（先重跑 build-app.sh）并校验 DMG 内 App 的 Gate payload/签名；发版前另按下方命令挂载核对 DMG 内 App CDHash == dist

# 产物读数（2026-12-29 只读核对）：
dist/ClamAwake.app/Contents/Resources/vd-engine version          # version=0.4.0 / arch=arm64
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/ClamAwake.app/Contents/Info.plist   # 0.4.0
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' dist/ClamAwake.app/Contents/Info.plist             # 12
codesign -dv --verbose=4 dist/ClamAwake.app 2>&1 | grep -E 'Identifier=|flags=|CDHash='
#   Identifier=com.clamawake.app / flags=0x10002(adhoc,runtime) / CDHash=365d0487d913bb85f3ce416a579274e212d43817
codesign -dv --verbose=4 dist/ClamAwake.app/Contents/Resources/Gate/com.clamawake.gate 2>&1 | grep -E 'Identifier=|flags=|CDHash='
#   Identifier=com.clamawake.gate / flags=0x10002(adhoc,runtime) / CDHash=1edf5651ff46899ac8f1c9038dd4397a61375073
codesign -dv --verbose=4 dist/ClamAwake.app/Contents/Resources/vd-engine 2>&1 | grep -E 'flags='   # flags=0x10002(adhoc,runtime)
codesign --verify --deep --strict --all-architectures dist/ClamAwake.app && echo verify_ok
ls -l dist/ClamAwake.app/Contents/Resources/Gate/                 # com.clamawake.gate(755) 与 gate-service.sh(755) 均在

# 冒烟（不要无参数运行构建出的 app，会起 GUI 挂住冒烟）：
dist/ClamAwake.app/Contents/MacOS/ClamAwake __usage_probe__; echo $?   # usage + 退出码 2
dist/ClamAwake.app/Contents/MacOS/ClamAwake readme | head -5           # 0.4.0 说明书（纯本地输出，不拉起 app）

# DMG 内一致性（发版资产必须核对；只读挂载）：
hdiutil attach dist/ClamAwake.dmg -nobrowse -readonly -mountpoint /tmp/clam-dmg
codesign --display --verbose=4 --arch arm64 /tmp/clam-dmg/ClamAwake.app 2>&1 | grep CDHash
hdiutil detach /tmp/clam-dmg
```

- 环境自检（只读）：`vd-engine doctor` 五项检查（`private_class` / `caffeinate` / `displays` / `keepalive_running` / `lid_sleep`）；`lid_sleep` warn 需人工处理，不在自动验收里代跑 `sudo pmset`。
- 引擎宿主回归 `--selftest`（会真实建一块虚拟屏再停掉，无 GUI、不碰 pmset 闸）：**本轮未跑**（生产 `ClamAwake` 正在保活、有虚拟屏，避免双虚拟屏干扰）；待生产空闲后补测并记录读数。不要写成已跑。
- **当前构建实测（2026-12-29，复评后最终构建 15:00 重建）**：`scripts/build-app.sh` 版本闸 0.4.0/12/协议 1；App/daemon/vd-engine 均 `adhoc,runtime`；Identifier 分别为 `com.clamawake.app` / `com.clamawake.gate` / `vd-engine-…`；deep verify 通过；`gate-service.sh` 可执行（755）；`vd-engine version`=0.4.0（arch=arm64）；**App CDHash=`365d0487d913bb85f3ce416a579274e212d43817`、daemon CDHash=`1edf5651ff46899ac8f1c9038dd4397a61375073`**（14:44 构建 `476303c4…` 与更早 `f5c121b9…` 等均已被取代，仅作历史注记）。`scripts/make-dmg.sh` 于 **15:00 用最终代码重建 `dist/ClamAwake.dmg`**，`hdiutil verify` VALID；挂载核对 **DMG 内 App/daemon CDHash == dist（`365d0487…` / `1edf5651…`）**；旧 DMG 全部作废。

## 2. 单测、脚本测试与集成测试（读数）

```sh
swift test --package-path shell                   # 单元测试
bash shell/Tests/Integration/gate-install-test.sh # gate-service.sh / install.sh 脚本测试（不碰真实 /Library）
bash shell/Tests/Integration/gate-service-e2e.sh  # 掌闸服务集成 e2e（1–19；测试 host + 假闸）
bash shell/Tests/Integration/auto-stop-e2e.sh     # 既有自动停止回归（回退模式；先 build-app）
```

**已回报读数（2026-12-29）**：

| 测试 | 命令 | 读数 | 覆盖摘要 |
|---|---|---|---|
| 单元测试 | `swift test --package-path shell` | **202/202 全过**（`ClamAwakeTests` 105：原 15 全过 + 新增含 C-1 代码签名绑定回归、C-2 票据/hold 前现读/重试、I-1 重连取消、M-1/M-2/M-3/M-5 等；`ClamAwakeGateTests` 97）；评审前基线 183 = 86+97 | 协议 JSON/长度/版本/错误码；requirement 构造与真实 ad-hoc 对拍；租约状态机（含 desired 不变量/写失败回滚/断连保留 desired）；store/reconcile（state owned/clean/corrupt/missing、desired 读写与补写）；GatePolicy 表驱动（两拍/确认/取消终态/启动恢复判定）；确认窗逻辑；菜单新项；测试环境四条件门禁逐变量核对；日志格式 |
| TestHost 运行时 | core-dev 测试宿主 | **51/51 通过** | 租约/状态/对账/写前日志/协议等运行时行为（core-dev 回报） |
| 安装/卸载脚本测试 | `bash shell/Tests/Integration/gate-install-test.sh` | **572 PASS / 0 FAIL（572/572）**（含 install.sh prompt_text 新断言与内联卸载新语义；复评独立复跑同为 572/0）；评审前基线 432、初修 542 | `gate-service.sh --test-root`：in-app install / replace / uninstall / verify 的路径/权限/内容/CDHash/pin/state.desired/root 暂存复验/实际 pmset 清闸与 `SleepDisabled=0` 核对/调用顺序/失败回滚/幂等/篡改拒绝/root 下拒绝 `--test-root`；`install.sh` 两拍（install/uninstall 标记/5 分钟/精确 action）/取消 exit 4/失败 exit 1/未安装卸载 exit 0/root 输出 `resume_desired` 决定恢复与清本地键/内联卸载核对；真实系统零改动核对 |
| 自动停止回归 | `bash shell/Tests/Integration/auto-stop-e2e.sh`（假引擎） | **98 PASS / 0 FAIL** | 回退模式：自动停止、预检、倒计时、电池/热压力、规则持久化、两拍、resume、日志、生产零影响；使用 `GateTestSupport/fake-engine.sh` 假引擎 |
| 掌闸服务 e2e | `bash shell/Tests/Integration/gate-service-e2e.sh`（假引擎） | **PASS=1016 / FAIL=0，场景 1–21 全绿**（**单实例**运行；15:00 最终构建单实例全量复跑 1016/0（`/tmp/clamawake-e2e-final5.log` 15:17）；新增场景 20 C-2、场景 21 I-1；评审前基线 929/0、1–19；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效——并发运行会 ABORT「另有 e2e 运行中，勿并发」） | 真 XPC 验签、确认窗自动应答、租约/断连/daemon 崩溃/重连/自动停止/回退/伪造 resume/desired 生命周期/身份拒绝/协议不匹配/多实例/收尾核对；+ 场景 20（C-2 allowPlugged→battery 重试）、场景 21（I-1 重连中 CLI 取消）、C-1 静态身份核对（见 §3.1）；使用 `GateTestSupport/fake-engine.sh` 假引擎 |

- **口径**：单测与 e2e 使用注入读数、假闸、测试 host 与**假引擎 `fake-engine.sh`**，**不是过夜验证，不是真实低电/真实热压力验证，也不覆盖真实 pmset 授权窗/真实确认窗点击/真实管理员授权路径/真实 vd-engine 建屏**。e2e 收尾核对（生产零影响，评审修复后最终读数）：`SleepDisabled=1`；生产 App pid **1640**、vd-engine pid **1645** 未变；`/Applications/ClamAwake.app` mtime=`1795960096`、sha256=`1f25882e76d887ceb80dd918daee651043673b3d7ae066a3eb311a765130a782` 未变；`/Library` 无 ClamAwake 新增；system 域无 `com.clamawake.gate`；gui 域无测试 job；无测试残留进程/tmp/默认域键；ColorSync profiles 238 未增、CPU ~2%/1%。

### 2.1 收口修复与测试口径（2026-12-29；含评审修复）

- **独立评审发现与修复（2026-12-29 下午；Critical 2 + Important 5 + Minor 6，详评审记录）**：**C-1** 测试钩子门禁改为四条件代码签名身份绑定（`CLAMAWAKE_TEST_PORT` + `Bundle.main.bundleIdentifier` 非 nil 且 ≠ 生产 id + 进程代码签名 identifier == bundle ID 且 ≠ 生产 id；symlink/裸路径/改 Info.plist 不重签均不生效）；**C-2** `.resume` 决策带票据（绑定 decision/mode/路径/desired），真正 hold 前现读 `state.desired`、非 true 不 hold；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；`fallback→ready` 不转服务无确认 hold；2.5s 重试每次重评估；**I-1** 重连期间 CLI `stop`/`mode`/`quit` 确认被取消不终止重连（重连继续/保护恢复、`applying` 不卡死）；**I-2** 升级自动恢复改由 root 自读旧 root state（`--was-gate-on`/`--desired`/`--resume-desired` 退役为兼容参数；旧 0.3.11 首次升级等 → `resume_desired=0`，不自动恢复、删本地 resume 键）；**I-3** root 属主 mktemp 暂存区复制载荷/App 副本、对 root 副本验签、实际落盘副本复验、暂存区内换位、`install.sh --uninstall` 固定内联命令并核对删除、`pgrep`/`pkill` 按可执行路径锚定；**I-4** `install`/`replace` 撤闸判据含实际 `SleepDisabled=1`、`verify_installation`/卸载核对 `SleepDisabled=0`；**I-5/M-6** SECURITY/文档机制更正（改 Info.plist/内容不改 CDHash，被拒来自 SecCode 有效性/资源封条；生产 daemon 准入 = SecCode 有效性 + pin 的 identifier+CDHash；测试钩子门禁绑定代码签名）；**M-1** toggle 真实路径保留 `source=toggle`；**M-2** 两拍去通配（无 `authAnnouncedAction` 视为未预告）；**M-3** probe 对 `unavailable` 重试一次（总 ≤ ~1.15s，R14 落实）；**M-5** hold 复验含 `preflightOK`、失败更新 `gate_desired`。
- **复评（2026-12-29 14:48–15:12；评审记录「复评（修复后）」）**：spec ✅ 通过（附发布前条件）/ 质量 approved；新增 Critical 0 / Important 0；上轮 C-1、C-2、I-1、I-2、I-4、I-5 关闭、I-3 可修部分关闭（ad-hoc 残余已登记）、M-1..M-6 全关闭；**新增 Minor 3 + 测试观察 1（非阻断，ledger）**：**Minor-1** `ClamAwakeApp.attemptResumeStart` 的 `.defer` 分支调用 `scheduleResumeRetry`，但重试 guard 只在 `engine.phase == .failed` 时触发、`phase == .stopped` 时不重试（效果仍 fail-closed：不启动、保留键、下次启动重试）；**Minor-2** `gate-service.sh` in-app install 的 `verify_installation` 仍用原用户路径 App 计算 client hash（非 root 暂存副本）；若安装期间原 App 被改动会在文件写入后 verify 失败（safe-fail 但需修复状态）；**Minor-3（测试装置）** e2e/auto-stop 测试 defaults 域固定（`com.clamawake.app.e2e.gate` / `com.clamawake.app.e2e`）且 e2e 清理全局 `pkill -KILL -x ClamAwakeGateTestHost`——多实例并发互踩（实测 3 实例并发致 4 项假 FAIL），建议域带 `$$` 或单实例锁；**Minor-4（低）** in-app 安装/替换现在保护中安装也先 `pmset 0`（旧 §6.5「闸不中断」→ 短暂停止后 adopt 重新 hold；安全方向，§17.5 已登记）。**C-1/C-2 独立隔离实证在新构建 `365d0487…` 上通过**：symlink 启动真构建（bundleID=nil）时测试端口无回复、测试 host 0 条 client-accepted/hold/pmset-write、假闸=0、假引擎未运行；C-2 对照：desired=false + plugged 改 battery 重试 → `resume-denied reason=desired-false`、无 hold/无 `pmset-write`/无确认窗、resume 键清。
- **测试运行注意**：**`gate-service-e2e.sh` 与 `auto-stop-e2e.sh` 不可并发运行**（测试 defaults 域固定 + 全局 `pkill -KILL -x ClamAwakeGateTestHost`，并发会互踩产生假 FAIL）；**e2e 脚本已实现共用单实例锁 `/tmp/clamawake-gate-e2e.lock`**（`gate-service-e2e.sh` 与 `auto-stop-e2e.sh` 共用；mkdir 原子锁 + pid；陈旧锁自动清；trap 释放；第二实例会 ABORT「另有 e2e 运行中，勿并发」）。仍建议单实例串行并确认本机无其他 e2e 实例；1016/0 为单实例读数（15:00 最终构建复跑 15:17 无并发、锁已生效；auto-stop 98/0），复评时 3 实例并发出现的场景 3 假 FAIL 非产品回归。
- **产品修复 3 条（e2e 收口时；写入代码，不在本文件修改范围）**：① `GateServiceClient`：gui 域 LaunchAgent 下 `NSXPCConnection(.privileged)` lookup error 3 → 仅测试服务名覆盖（`CLAMAWAKE_TEST_GATE_SERVICE`）时改用用户域连接，生产仍 `.privileged`；② 真 bug：daemon 被 `kill -9` 后 launchd 快速重启只触发 `interruptionHandler`、不触发 `invalidationHandler`，原实现不判租约失效 → 不重连/不回滚；已补 `interruptionHandler` 与 `invalidationHandler` 同走 `leaseConnectionInvalidated`（场景 11/19 修复后全绿）；③ `EngineController`/`GatePolicy`/`GateEnvironmentTests` 新增门禁钩子 `CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING`（评审 C-1 后统一走四条件门禁）（测试 fake 模式：需显式 `CLAMAWAKE_TEST_ENGINE_PATH` 指到 stub、绝不回退 bundled 真实 `vd-engine`；起 stub 后直接进入 running、不调 CoreGraphics/不建虚拟屏）；`CLAMAWAKE_TEST_ENGINE_PATH` 在测试下优先于 App 内 bundled 引擎，生产不变；`GateEnvironmentTests` Key 数 11→12。
- **测试钩子门禁（评审 C-1 起）**：全部 `CLAMAWAKE_TEST_*` 仅在**测试签名副本**生效（四条件见上）；测试副本改 bundle id 并重签 runtime 后 codeID == 测试 bundle id → 可用；symlink/裸路径启动真构建、改 Info.plist 不重签不激活钩子；生产 daemon 准入仍 = SecCode 有效性 + pin 的 identifier+CDHash，测试连接受真实 requirement 约束、无跳过验签开关。**C-1 回归方式（e2e-dev 说明）**：e2e 脚本**不启动 symlink/裸路径测试 App**（钩子失效会回退生产控制端口/pin/日志路径，风险大不硬加）；负例由 `GateEnvironmentTests.testCodeSigningBindingRegressionCases`（nil bundleID、codeID≠bundleID、生产 id、缺 codeID 等）与评审独立复验覆盖；e2e 场景 1 新增静态只读断言——两测试 App 的 `codesign` identifier == bundle id（正例绑定）、生产 App identifier == `com.clamawake.app`；脚本注释已写明。
- **测试口径**：**全部自动化集成（`gate-service-e2e.sh` / `auto-stop-e2e.sh`）均使用 `shell/Tests/Integration/GateTestSupport/fake-engine.sh` 假引擎 stub**（忽略参数、常驻、SIGTERM/SIGINT 干净退出），不启动真实 `vd-engine`、不建虚拟屏、不调用 CoreGraphics/WindowServer。真实 vd-engine 建屏/`--mirror-main` 不再进自动化，归实机验收（§6）。
- **事故教训**：测试 App 若启动真实 `vd-engine`/`--mirror-main` 并与生产虚拟屏并存，可能触发 macOS ColorSync/WindowServer 泄漏卡死（已知虚拟屏问题；本次测试期间触发过一次，重启 Mac 后恢复，ColorSync profiles 238 未增）。**自动化测试禁止创建真实虚拟屏**；实机虚拟屏测试只在用户在场、无生产虚拟屏或可重启的时段做。
- 测试隔离边界（硬约束，自动化已遵守；本轮自动化在换装前运行，换装后未再跑自动化）：自动化测试绝不改 `/Applications/ClamAwake.app`、不停止生产 App、不执行真实 `pmset -a disablesleep`、不写 `/Library/LaunchDaemons` 或 `/Library/PrivilegedHelperTools`、系统域不出现 `com.clamawake.gate`；测试用临时目录 App 副本（改 bundle id + 重签 runtime）、独立控制端口、测试 Mach 服务名、用户域 LaunchAgent、假 pmset 文件、临时 pin/state/log。实机验收记录见 §6。

## 3. 服务 e2e 场景（1–21）与结果位

> **结果：2026-12-29 `gate-service-e2e.sh`（假引擎版）PASS=1016 FAIL=0，场景 1–21 全绿**（**单实例**；15:00 最终构建已单实例全量复跑 1016/0（`/tmp/clamawake-e2e-final5.log` 15:17）；场景 1–19 为设计验收；新增场景 20=C-2 回归、场景 21=I-1 回归；场景 1 含 C-1 静态身份核对；e2e-dev task-11 收口读数；复评独立复跑 1016/0 同为单实例；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效（mkdir 原子锁+pid、陈旧锁自动清、trap 释放；并发 ABORT）；测试用 `GateTestSupport/fake-engine.sh` 假引擎，**不启动真实 vd-engine、不建虚拟屏**）。下列为设计验收场景与判据（设计单 §9.4）；评审回归与复评见 §3.1。

| # | 场景 | 关键判据 | 结果 |
|---|---|---|---|
| 1 | 就绪与探测 | App 启动后 `gate_service=ready`、`gate_lease=none`、`gate_pending=` 空、`gate_last_result=` 空、`gate_desired=no`；旧字段仍在 | 通过 |
| 2 | CLI 两拍 + 确认窗允许（开启） | `start` 首拍 exit 5 + prompt 含「确认窗」「无需输入管理员密码」；第二拍快照；`protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`gate_last_result=applied`、`gate_desired=yes`；假闸=1；`shell.log` 有 `gate-confirm … result=allowed`、`gate-write path=service … applied` | 通过 |
| 3 | 取消/超时回滚（开启） | `cancelled`/`timeout` 后 `phase=stopped`、`protecting=no`、`sleep_guard=off`、`gate_lease=none`、`gate_last_result=cancelled|timeout`、假闸=0、无引擎、`resumeKeepAliveOnLaunch=false` | 通过 |
| 4 | 关闭两拍（运行中） | allow：`stop` 两拍 → `protecting=no`、`sleep_guard=off`、`gate_lease=none`、`applied`、假闸=0；cancel：保持 `protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`cancelled` | 通过 |
| 5 | 残留态 stop | 假闸=1 未保护 → `stop` 需两拍；取消→仍 `sleep_guard=on`、`protecting=no`；允许→`sleep_guard=off` | 通过 |
| 6 | mode 两拍 | `mode plugged` allow/cancel；`mode battery` allow/cancel：mode/闸/lease 终态符合 §5.2 | 通过 |
| 7 | quit 两拍 | allow → 进程消失 + 假闸=0 + gate.log 有 release/disconnect；cancel → 仍存活、`protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`cancelled`；无闸 `quit` 直接 `bye` | 通过 |
| 8 | 启动自动恢复（须 root desired=true） | 两拍 start 成功 → `kill -9` App → 重启（无 auto-allow）→ 自动 `protecting=yes`、`sleep_guard=on`、`gate_lease=held`、假闸=1、`gate_desired=yes`；无 `gate-confirm` | 通过 |
| 9 | 自动停止自动撤闸 | `countdown 1` + start → 约 60–70s 后 `protecting=no`、`last_auto_stop=countdown`、`sleep_guard=off`、`gate_lease=none`、假闸=0、`gate_last_result=applied`；`shell.log` 有 `auto-stop` 与 `gate-write path=service action=release source=auto` | 通过 |
| 10 | App 崩溃/被杀自动撤闸 + desired 保留 | `kill -9` App → ≤2s 假闸=0、`gate.log` `disconnect-release … desired=kept`、state owned=false、desired 保留 true；重启自动 hold、假闸=1、`gate_desired=yes` | 通过 |
| 11 | daemon 崩溃对账 + App 重连（desired 门） | `kill -9` host → launchd 重启 → 对账假闸=0、desired 保留 → App ≤4s 重连 hold → 假闸=1、`gate_lease=held`；host 停掉不重启 → 回滚 `protecting=no`、`resume=false`、`gate_last_result=failed`、假闸=0、`gate-lease-lost action=rollback`；desired=false 时重连被拒/回滚 | 通过 |
| 12 | 身份拒绝 | 未钉客户端连测试服务 hold → 无回复/失效、假闸=0；改了 bundle id 重签的 App 副本 → `gate_service=unavailable`、不持租约 | 通过 |
| 13 | 协议不匹配 | test host `--protocol-version 2`（或 pin protocol=2）→ `gate_service=mismatch`、回退路径判定（fake 执行器，不弹真实 osascript） | 通过 |
| 14 | 回退路径（无服务/不可用） | `CLAMAWAKE_TEST_SLEEP_GUARD` 静态假闸跑既有两拍行为；`mode plugged/battery`、`quit` 两拍；服务不可用（有 pin 无服务）→ `gate_service=unavailable` 走 fake 回退 | 通过 |
| 15 | 预检拒开 | 服务/回退各一：不建屏、不弹确认、不写预告、清旧标记、`last_auto_stop=battery|thermal`、`start-blocked` 日志 | 通过 |
| 16 | 多连接/多实例幂等（可选） | 两测试 App 各持租约：停一个闸仍 1；停另一个闸 0；重复 stop 幂等 | 通过 |
| 17 | 收尾核对 | 真实 `pmset -g` SleepDisabled 与测试前一致；生产 pid 不变；`/Library/LaunchDaemons` 无新文件、系统域无 `com.clamawake.gate`；gui 域测试 job 已 bootout；tmp 清理 | 通过 |
| 18 | 伪造 resume 不产生 hold/不弹闸 | A：desired=false + 伪造 resume/battery → 不启动、无 hold、无窗、假闸=0、`resume-denied`、本地键被清；B：desired=true 经 kill -9 后重启 → 自动 hold；C：显式 quit 后 desired=false → 同 A；D：desired=false 的 plugged 恢复不涉闸 | 通过 |
| 19 | desired 生命周期 | start→true；stop→false；mode plugged→false；自动停止→false；quit→false；kill -9→true；daemon kill -9 对账后保持；取消/超时后仍 false；hold 写失败回滚；release pmset 0 失败 desired 已 false、gate_owned 保留 | 通过 |
| 20 | **C-2 回归（评审新增）**：desired=false + `resume=true` + `keepAliveMode=plugged` 启动（假引擎缺失 → `phase=failed` 触发 2.5s 重试）→ 重试前改 `battery` 并提供假引擎 | 重试重评 `resumeDecision` 得 `resume-denied reason=desired-false`；全程 `CONFIRM=cancel` 无 `gate-confirm`、无 `gate-write hold`、`gate.log` 无 hold/无 `pmset-write 1`、gate=0、state desired=false、resume 键清、保护未起 | 通过 |
| 21 | **I-1 回归（评审新增）**：battery 租约持有（allow 建立 desired=true 后以 `CONFIRM=cancel`+resume 重启自动 hold）→ 停正常 host 并以 `--fail-write` hold 拉起测试 host（重连持续失败：`applying=true`、`gate_pending=apply`、lease=none、gate=0）→ `kill -9` 该 host 由 launchd 拉起（测试 LaunchAgent 增 `ThrottleInterval=1` 避免 10s 重启节流）→ CLI `stop` 首拍 exit 5/确认窗、第二拍自动 cancel → 恢复普通 host | `gate-confirm release stop cancelled`、`gate-lease-restored`、重连 hold 成功；终态 `protecting=yes`/`sleep_guard=on`/`gate_lease=held`/`gate_pending=` 空/`gate_last_result=applied`/gate=1/desired=true 且 1.2s 后仍保持；未出现 `gate-lease-lost rollback` | 通过 |

### 3.1 独立评审回归场景（评审 C-1/C-2/I-1 等；2026-12-29 收口；复评通过）

> **复评（2026-12-29 14:48–15:12）**：上轮 C-1/C-2/I-1..I-5/M-1..M-6 全关闭、新增 Critical 0 / Important 0；R1–R9 结果见下表（R1/R3 含复评隔离实证）；新增 Minor 3 + 测试观察 1 记 ledger（见 §2.1）。

| # | 场景 | 关键判据 | 结果 |
|---|---|---|---|
| R1 | **C-1 门禁负例**：symlink/裸路径启动真构建（bundle id=nil）+ `CLAMAWAKE_TEST_PORT` + `GATE_CONFIRM=allow` + 假引擎 | 测试钩子不生效：不自动应答、无 `gate-confirm … result=allowed`、不产生 hold；测试端口不激活；不得静默开闸 | 通过（`GateEnvironmentTests.testCodeSigningBindingRegressionCases` 单测 + **复评在新构建 `365d0487…` 上独立隔离实证**：symlink 真构建启动时测试端口无回复、测试 host 0 条 `client-accepted`/`hold`/`pmset-write`、假闸=0、假引擎未运行、生产未触达；e2e 不启动 symlink/裸路径测试 App——钩子失效会回退生产端口/pin/日志路径） |
| R2 | **C-1 正例**：测试副本改 bundle id 并重签 runtime（codeID=测试 bundle id）+ 测试服务/pin | 测试钩子生效（两拍/确认窗自动应答/假引擎正常）；真 XPC requirement 仍生效 | 通过（e2e 场景 1 静态只读断言两测试 App `codesign` identifier == bundle id；全量 1–21 运行即正例；单测覆盖） |
| R3 | **C-2 allowPlugged→battery**：desired=false + 本地 resume=true + 启动时 plugged，进入 running 前（或 2.5s 重试时）改 battery | 不 hold、无确认窗（`CONFIRM=cancel` 下也无 `gate-confirm`）、回滚清 resume 键、`resume-denied reason=desired-false`（或 mode-changed/ticket-mismatch） | 通过（e2e 场景 20 + 单测 `testResumeAllowPluggedTicketCannotHoldAfterModeSwitchToBattery` 等；**复评在新构建 `365d0487…` 上独立隔离实证**：`resume-denied reason=desired-false`、无 hold/无 `pmset-write`/无确认窗、resume 键清，与旧版 hold/闸=1 对照） |
| R4 | **C-2 fallback→ready**：启动评估为回退票据（battery），进入 running 前服务变 ready | 仍走回退 osascript（密码窗），不转服务路径无确认 hold | 通过（单测 `testResumeFallbackToReadyNeverServiceHolds`） |
| R5 | **C-2 重试**：首次 failed 后改 mode/desired 再重试 | 每次重试重新评估 desired/mode；desired 非 true 不 hold | 通过（e2e 场景 20 + 单测 `testResumeRetryReevaluatesAndDoesNotBypassDesired`） |
| R6 | **C-2 hold 前现读**：`.resume` 票据允许但 hold 前 desired 变 false/读不到 | 不发 XPC hold；`resume-denied reason=desired-false` / `resume-deferred reason=desired-unknown`；回滚清 resume 键 | 通过（单测 `testResumeHoldDeniedWhenDesiredBecomesFalseAtHoldTime`、`testResumeHoldDeferredWhenDesiredUnknownAtHoldTime`） |
| R7 | **I-1 重连中 CLI 取消**：daemon 崩→重连中发 `stop`/`mode plugged`/`quit`，确认窗取消 | 重连继续/租约恢复、`protecting=yes`、`gate_pending=apply` 不永久卡死；允许后才取消重连/撤闸/退出 | 通过（e2e 场景 21 + 单测 `testReconnectStopConfirmCancelKeepsReconnecting` 等） |
| R8 | **M-1 toggle**：CLI `toggle` 走真实路径 | 确认窗文案与 `shell.log` `gate-confirm … source=toggle` 保留 `toggle` | 通过（单测 `testRealToggleStopPathUsesToggleRequestText`、`testRealToggleStartPathUsesToggleRequestText` 等） |
| R9 | **M-3 probe 重试**：daemon 空闲退出后冷启动（初始 `unavailable` 后恢复） | 探测短重试一次后回 ready/回退判定正确（总 ≤ ~1.15s） | 通过（单测 `testProbeWithRetryRetriesOnlyUnavailableOnce`） |

## 4. CLI 契约验收点（0.4.0）

- **退出码**：0 成功/读到状态/受理（含第二拍立即返回快照）；1 `phase=failed`；2 用法错（未知命令、参数缺失、`battery-stop` 非 `on|off|5–95`、`thermal-stop` 非 `on|off`、`countdown` 非 `off|0|1–1440`）；3 控制端口不可达；5 授权预告（非成功非失败，转达后 5 分钟内重跑）。不新增退出码。
- **两拍**：CLI 中会改闸的 `start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit` 首跑只输出 `needs_user_auth=yes` + `prompt_text=`（退出码 5，不执行不弹窗）；5 分钟内重跑同一命令才执行。标记 `authAnnouncedAt`/`authAnnouncedAction` 均须存在且 **`authAnnouncedAction` 精确等于该 request**；**缺失 action 视为未预告（无通配；评审 M-2）**。闸已是目标值不进两拍。**`mode` 与 `quit` 已纳入两拍**（0.3.11 的「不进两拍」说明作废）。预检拒开 `start` 不出预告、不进两拍；被拒会清掉旧预告标记，条件恢复后下一次 `start` 必须重新从 exit 5 开始。`toggle` 的真实路径在确认窗与 `gate-confirm` 日志保留 `source=toggle`（评审 M-1）。
- **两拍后的窗口类型**：服务模式（`gate_service=ready`）→ App 内确认窗（`prompt_text` 含「确认窗」「无需输入管理员密码」；点允许免密；取消/超时=不改闸）；回退模式（`not_installed`/`unavailable`/`mismatch`）→ 系统管理员密码窗（`prompt_text` 含「管理员授权窗」「输密码」；取消=不改闸）。
- **取消/超时终态**：开启类回滚（`phase=stopped`、`protecting=no`、`sleep_guard=off`、`gate_lease=none`、`resumeKeepAliveOnLaunch=false`）；关闭类保持原状（运行中 `protecting=yes`、`sleep_guard=on`、`gate_lease=held`；残留态仍停）；`mode` 整个换档不生效；`quit` 服务模式不退出（`protecting`/`sleep_guard`/`gate_lease` 不变），**回退模式 quit 取消仍照退**（0.3.11 旧行为）；无闸可退的 `quit` 直接 `bye`（服务模式仍 release-sweep 清 desired）。**重连期间**的 CLI `stop`/`mode`/`quit` 确认被取消：不终止重连（重连继续恢复租约/保护，`gate_pending=apply` 不卡死；评审 I-1）；允许后才取消重连/撤闸/换档/退出。
- **第二拍语义**：立即返回状态快照（`gate_pending=confirm|apply` 或已落定），不等待点击；`start --wait` 只等到建屏完成/非 starting（不等确认窗）；终态通过轮询 `status` 直到 `gate_pending=` 空且 `gate_last_result` 落定；`quit` 等进程消失/端口不可达。
- **status 字段**：原字段与顺序不变；追加 `gate_service`、`gate_lease`、`gate_pending`、`gate_last_result`、`gate_desired` 五行（值域见 [ARCHITECTURE.md](ARCHITECTURE.md) §9）。`sleep_guard` 继续如实读实际闸；`gate_desired` 在服务 ready 时取 state 现读，未安装/不可达/读取失败=unknown，回退模式恒 unknown。
- **预检拒开与两拍**：不写也不清 `resumeKeepAliveOnLaunch`；运行中/启动中 `start` 纯空操作（不跑预检、不清 `last_auto_stop`、不发通知、不写日志）。
- **探测与重连（评审 M-3/I-1）**：`probe()` 对 `unavailable` 短重试一次（每次 ≤0.5s，总 ≤ ~1.15s）；daemon 被 `kill -9` 后 launchd 快速重启可能只触发 `interruptionHandler`，与 `invalidationHandler` 同走租约失效处理；重连中 CLI 确认被取消不终止重连。
- **升级/安装自动恢复（评审 I-2）**：`--was-gate-on`/`--desired`/`--resume-desired` 退役为兼容参数；root 自读旧 root state 与实际 pmset，`resume_desired=1` 仅当旧 state 有效且 `desired=true` 且 `gate_owned=true`；旧 0.3.11 首次升级、plugged、残留闸、App 未运行、state 损坏 → `resume_desired=0`（清残留闸、删本地 resume 键、不自动恢复，需手动 `start`）；`resume_desired=1` 才写本地键并轮询 battery 终态（`protecting=yes`/`sleep_guard=on`/`gate_lease=held`/`gate_desired=yes`）。
- **测试环境变量门禁（评审 C-1）**：全部 `CLAMAWAKE_TEST_*` 仅当 `CLAMAWAKE_TEST_PORT` 已设、`Bundle.main.bundleIdentifier` 非 nil 且 ≠ 生产 id、本进程代码签名 identifier == bundle id 且 ≠ 生产 id 时生效；symlink/裸路径/改 Info.plist 不重签不生效；生产环境不要设置。
- **自动停止相关命令**：`battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1–1440>`（`0` 等价 `off`）不弹窗、不进两拍；执行后直接返回新 `status`。`battery-stop <n>` 会同时打开电池规则。服务模式下它们（及倒计时）间接触发的自动停止会直接自动撤闸（不询问）；回退模式保留旧残留边界。
- **菜单核对**：`AutoStopMenuTests` 覆盖新增「掌闸服务」子菜单项/文案（未安装时旧标题仍成立；服务 ready 注入时「开关免密」/修复/卸载项）与自动停止子菜单；**CUA 真点菜单未做**（实机验收 K/L/M 待做）——不写已点验。

## 5. 自动停止四格验收（双态）

| 格 | 场景 | 状态 | 通过读数 / 待做说明 |
|---|---|---|---|
| ① 插电档倒计时**过夜** | `mode plugged` + `countdown 30` + `start --wait` + 合盖过夜 | **待做（未验证）** | 次晨：`status` 为 `protecting=no`、`last_auto_stop=countdown`（若 app 未重启）、`countdown_remaining=` 空、`sleep_guard=off`；`shell.log` 有 `auto-stop reason=countdown countdown_minutes=30`，时间戳≈起点 + 30 分钟；`vd-engine list` 无 `kya=yes` 屏；无 vd-engine / caffeinate 进程。本轮只做了注入读数下的 1 分钟倒计时（含运行中改值重计/取消）到点自动停止。 |
| ② 电池档真实低电**过夜** | `mode battery` + 默认 20% + 真实电池用到阈值 + 合盖过夜 | **待做（未验证）** | 服务模式：自动停止后应 `protecting=no`、`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`（无残留，下次启动不自动恢复）；回退模式：`sleep_guard=on` 残留，需菜单出口/下次 stop。`shell.log` 有 `auto-stop reason=battery battery_percent=<p> threshold=20`。本轮只用注入电量 + 假闸/测试 host 验证机制。 |
| ③ 热压力 | 真实设备热压力达到 serious/critical | **待做（未验证）** | 本轮用 `CLAMAWAKE_TEST_THERMAL=serious` 验证预检拒开与运行中触发（`last_auto_stop=thermal`、`shell.log` 有 `auto-stop reason=thermal thermal=serious`）；真实机体热压力场景未复现。 |
| ④ 预检拒开 | 电池档/`plugged` 档 + 已越线读数时 `start` | **机制已验证（注入）**；实机待验 | e2e 已验（回退模式）：`protecting=no`、`phase=stopped`、`last_auto_stop=battery/thermal`、`shell.log` 有 `start-blocked reason=…` 行、无引擎进程、不弹授权；电池档被拒会清两拍预告标记，条件恢复后重新 `exit 5` 预告；关闭对应规则/接电/降温后可正常开启；启动恢复路径同受预检并保留 resume=1。服务模式预检判据待服务 e2e 回报。 |

补充：自动停止后的 `last_auto_stop` 是进程内存值，app 重启即空；跨重启的验收依据看 `shell.log`。通知是 best-effort，不作为通过判据。**服务模式的自动停止会经服务 release 自动撤闸并清 desired；回退模式保留 0.3.11 的不自动撤闸边界**。已知极端窗口（回退模式：电池档补闸提示在途时触发自动停止、用户稍后允许）会留下 `protecting=no` + `sleep_guard=on` 的残留，按不回退自愈边界记录。

## 6. 实机验收 A–N（需用户在场、一次管理员授权；不在自动化里跑）

> 前置：最终 0.4.0 DMG 为 15:00 构建（App CDHash `365d0487…`、daemon `1edf5651…`、DMG 内 == dist）；单测 202/202、脚本 572/572、服务 e2e 1016/0（场景 1–21，单实例、15:00 构建 15:17 复跑）、自动停止回归 98/0 已过。**实机验收已于 2026-12-29 15:21–15:26 进行（用户在场）**：`scripts/install.sh dist/ClamAwake.dmg` 两拍 + 一次管理员授权完成换装（15:21）；AI 通道 start/stop/start 真窗点击（允许路径）、App 被杀自动撤闸与 desired 自动恢复已实测（详见下表）。**当前状态：独立复评已通过；已换装 0.4.0；实机 B/D/G 已完成（部分），C/E/F/H/I/J/K/L/M/N 与真窗取消/超时仍待点验**；**发布前剩余：待点验项与发版（push/tag/Release 待用户决定）**。记录回写本表（读数、时间、版本、例外）。

| 项 | 场景与通过读数 | 状态 | 实测读数 / 日期·版本 / 例外 |
|---|---|---|---|
| A | **构建产物静态核对**：0.4.0/12；App/daemon 含 `runtime`，Identifier 分别 `com.clamawake.app`/`com.clamawake.gate`；deep verify 通过；`gate-service.sh` 可执行；`vd-engine version`=0.4.0；DMG 内 App CDHash == dist | **已做（自动化静态核对 + 实机安装位核对，2026-12-29）** | App CDHash=`365d0487d913bb85f3ce416a579274e212d43817`；daemon=`1edf5651ff46899ac8f1c9038dd4397a61375073`；DMG 15:00 重建、`hdiutil verify` VALID、DMG 内 App/daemon == dist；实机：`/Applications/ClamAwake.app` 0.4.0(12)、CDHash `365d0487…`、runtime（15:21） |
| B | **升级安装（一次授权；从 0.3.11 首次升级）**：`sh scripts/install.sh dist/ClamAwake.dmg` → 首跑 exit 5（`needs_user_auth=yes` + prompt_text 新语义）；转达后 5 分钟内重跑 → **仅弹一次管理员密码窗**；root 按实际 `SleepDisabled=1` 清残留闸、换 App、装服务、写 pin+state；旧 root state 不存在 → **`resume_desired=0`**；`install.sh` 删除本地 `resumeKeepAliveOnLaunch` 键、不自动拉起保活；无第二次密码窗、exit 0 | **已做（2026-12-29 15:21，用户在场）** | **两拍：首拍 exit 5；第二拍一次管理员授权成功（无第二次密码窗）；exit 0**。`/Applications/ClamAwake.app` 0.4.0(12)、CDHash `365d0487…`、runtime；`/Library/PrivilegedHelperTools/com.clamawake.gate` root:wheel 755；plist root:wheel 644、`RunAtLoad=true`；pin `client_cdhash=365d0487…`、`daemon_cdhash=1edf5651…`；state `{gate_owned:false, desired:false}`；`launchctl print system/com.clamawake.gate` 可见；`gate.log` 有 start / reconcile clean / self-check ok / client-accepted。装机后：`phase=stopped`、`protecting=no`、`sleep_guard=off`、`gate_service=ready`、`gate_desired=no`；`pmset SleepDisabled=0`；本地 resume 键已删除；`keepAliveMode=battery`——符合 I-2（0.3.11 首次升级不自动恢复、清残留闸）。观察：装机后立即第一次 `status` 曾返回 `gate_service=unavailable`（daemon 刚 idle-exit/冷启动 + 打开 App 负载），重复探测后 ready（空闲退出后冷启动实测 0.56s 正常）——冷启动竞态观察，非阻断（见下）。 |
| C | **免密开关（菜单）**：菜单点「关闭合盖不睡眠」→ 立即生效无密码：`protecting=no`、`sleep_guard=off`、`gate_lease=none`、`pmset` 0；再点「开启」→ 无密码：`protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`pmset` 1；右键同样 | 待做（本轮未点验菜单；用户顺手点验） | 待填 |
| D | **AI 两拍 + 确认窗**：电池档运行中 `ClamAwake stop` → exit 5（prompt 含确认窗/无需密码）；重跑 → CLI 立即返回快照（`gate_pending=confirm`），App 弹确认窗到最前；点「取消」→ app 仍运行、`protecting=yes`、`sleep_guard=on`、`gate_last_result=cancelled`；再走一次点「允许」→ `protecting=no`、`sleep_guard=off`、`gate_last_result=applied`；`start` 同（取消回滚 → phase=stopped；允许生效）；等 120s 不点 → `gate_last_result=timeout`、状态按取消处理 | **已做（允许路径；取消/超时真窗未点验，e2e 覆盖）** | **实机（2026-12-29 15:22–15:24，用户点击确认窗）**：`start`（电池档、保护关闭）：首拍 exit 5；prompt_text=「即将弹出确认窗：请先告知用户『ClamAwake 将弹出确认窗，请点击『允许』以开启合盖不睡眠（无需输入管理员密码）』…」；第二拍 exit 0，快照 `phase=running display_id=5 protecting=yes sleep_guard=off gate_pending=apply gate_desired=yes gate_last_result=` 空；**用户点「允许」后**（约 1s 轮询）→ `protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`gate_pending=` 空、`gate_last_result=applied`、`gate_desired=yes`；**无管理员密码窗**。`stop`（运行中）：首拍 exit 5（关闭/恢复睡眠确认窗、无密码）；第二拍 exit 0（快照 `protecting=yes sleep_guard=on gate_lease=held gate_pending=apply gate_desired=no`）；用户允许后 → `phase=stopped protecting=no sleep_guard=off gate_lease=none gate_pending=` 空 `gate_last_result=applied gate_desired=no`。再次 `start`：同两拍+允许 → `phase=running display_id=6 protecting=yes sleep_guard=on gate_lease=held gate_last_result=applied gate_desired=yes`。**取消/超时真窗未点验**（e2e 场景 3–7 覆盖）。 |
| E | **`mode`/`quit` 纳入两拍**：运行中 `mode plugged` → exit 5 → 允许 → mode=plugged、闸 off、保活仍在；取消 → mode=battery、闸 on。plugged 保护中 `mode battery` → exit 5 → 允许 → mode=battery、闸 on；取消 → 仍 plugged、闸 off。`quit`（闸 on）→ exit 5 → 第二拍确认窗允许 → 退出、闸 0；取消 → 不退出、保活仍在。无闸 `quit` 直接退出 | 待做（本轮未点验 `mode`/`quit` 真窗） | 待填 |
| F | **其他命令不确认**：运行中 `status`、`countdown 5`、`battery-stop 25`、`thermal-stop off`、`login off/on` 均不两拍、不弹窗；恢复原配置 | 待做（本轮未逐项点验；`status` 多次无弹窗） | 待填 |
| G | **崩溃兜底（goal-18b9e3）**：电池档 start 允许后（闸=1、desired=true）→ `kill -9 <app pid>` → ≤2s `SleepDisabled=0`、`gate.log` 有 `disconnect-release … desired=kept`；state.desired 仍 true → 重开 App（或 CLI）→ resume 自动恢复保活（无确认窗）、`gate_lease=held`、闸=1。再试 `sudo kill -9 <gate pid>` → launchd 重启对账（闸短暂 0、desired 保留）→ App 重连后闸=1（`gate.log` 有 reconcile/hold）；并试 bootout daemon 不重启 → App 4s 内回滚保活（`gate-lease-lost action=rollback`，`protecting=no`、闸 0）。另：菜单/CLI 正常 `quit`（闸 0、desired=false）后重开 App → **不**自动恢复（需手动 start） | **部分已做（App 被杀自动撤闸 + 自动恢复已过；daemon kill/bootout 与正常 quit 后不自动恢复未实机）** | **实机（2026-12-29 15:24–15:26）**：保护中（app pid 80835、display 6、`SleepDisabled=1`、resume 键=1）`kill -9 80835` → **≤0.25s 实测 `pmset SleepDisabled=0`**；`gate.log`：`disconnect-release pid=80835 count=0 gate=0 desired=kept`；state `desired=true owned=false`。**已知残留（与旧版同源，后续项）**：SIGKILL App 后其子进程 `vd-engine` 与 `caffeinate` 仍为孤儿（本次手工 TERM/KILL 清理后才重启；否则重启会有双虚拟屏/孤儿断言）——见下「已知限制」。清理孤儿后 `open -b com.clamawake.app` 重启：`shell.log` `resume-allowed`；`gate.log` `hold pid=82043 count=1 gate=1 desired=true reason=resume`；`status`：`phase=running display_id=7 protecting=yes sleep_guard=on gate_lease=held gate_pending=` 空 `gate_last_result=applied gate_desired=yes`；`pmset=1`；**无确认窗**（desired=true 自动恢复）。**未实机**：`sudo kill -9` daemon 对账/重连、bootout 不重启回滚、正常 `quit` 后重开不自动恢复（e2e 场景 10/11/19 覆盖）。 |
| H | **自动停止自动撤闸**：电池档 `countdown 1` + `start`（允许）→ 约 1 分钟后 `protecting=no`、`last_auto_stop=countdown`、`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`、闸 0（无残留）；`shell.log`/`gate.log` 有 auto-stop/auto release | 待做（本轮未点验真实自动停止场景；e2e/auto-stop 覆盖） | 待填 |
| I | **重启/断电语义**：保活中重启机器（用户在场）→ 开机后（未登录/未恢复前）`pmset -g` `SleepDisabled=0`（daemon 启动对账）；登录后 App 恢复保活 → 闸=1。若不做真重启，可用 `sudo kill -9` 两者 + 手写 state owned 后 bootstrap 模拟对账（记录为机制验证，不称重启实测） | 待做（真实重启/断电本轮未做） | 待填 |
| J | **回退路径**：菜单「卸载掌闸服务（恢复密码授权）…」或 `sh scripts/install.sh --uninstall` → 卸载完成；`gate_service=not_installed`；`/Library` 三处 + 日志已清；电池档 `start`/`stop` 恢复系统管理员密码窗（两拍仍在；prompt 为密码措辞）；自动停止后保留残留边界；旧 0.3.11 DMG 可装回并正常工作 | 待做（卸载/回退本轮未点验；脚本测试/单测覆盖） | 待填 |
| K | **手工 DMG 路径**：用 DMG 里的 App 拖进 /Applications 覆盖/全新安装（不跑 install.sh）→ 未装服务时回退密码；菜单「安装掌闸服务（一次授权，之后开关免密）…」→ 授权一次 → `gate_service=ready`，之后免密；卸载菜单恢复。若在保活中点安装，观察闸短暂 off 后恢复（或按设计不中断）并记录读数 | 待做（手工 DMG 安装本轮未点验；本次为 install.sh 本地 DMG 路径） | 待填 |
| L | **不匹配/复制**：把 App 拷到另一路径用同一构建运行 → CDHash 相同仍可用（记录）；改 Info.plist 重签的副本 → `gate_service=unavailable`、回退密码，不持租约；`kill -9` daemon 或停服务后入口回退 | 待做（复制/不匹配本轮未点验；e2e 场景 12/13 覆盖） | 待填 |
| M | **日志与残留**：检查 `gate.log`/`shell.log` 事件齐全；卸载后无 daemon 进程、无 plist、无 pin/state/log、系统 `SleepDisabled=0`；`/Applications/ClamAwake.app` 可删 | 待做（卸载后清理未点验；本轮已核对 gate.log/shell.log 事件齐全、pin/state/属主权限） | 待填 |
| N | **自动恢复授权（伪造 resume 封堵）**：服务 ready 且 desired=false（先正常 quit）→ `defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true`、`defaults write com.clamawake.app keepAliveMode -string battery` → 杀掉/拉起 App → 不自动开启、不弹确认窗、闸保持 0（`pmset -g`）、`status` 为 `protecting=no`、`sleep_guard=off`、`gate_desired=no`、本地 resume 键被清、`shell.log` 有 `resume-denied`；随后保活中 `kill -9` App（desired=true）→ 重启 App → 自动恢复（无确认窗）、闸=1；再正常 `quit` → 重启 → 不自动恢复。测试后清掉伪造键 | 待做（伪造 resume 本轮未点验；e2e 场景 18/19 与单测覆盖；G 已实测 desired=true 自动恢复） | 待填 |

**实机观察与已知限制（2026-12-29 15:21–15:26）**

- **冷启动竞态观察（非阻断；已知观察）**：装机后立即第一次 `status` 返回 `gate_service=unavailable`（daemon 刚 idle-exit/冷启动 + 打开 App 负载），随后重复探测 ready；空闲退出后冷启动实测 **0.56s** 正常。`probe()` 对 `unavailable` 已短重试一次（M-3）；若再次复现可考虑提高 idle 超时/常驻（记为后续观察，不改本轮）。
- **SIGKILL App 后孤儿子进程（已知限制，后续卡）**：`kill -9 <App pid>` 后 daemon 自动撤闸（≤0.25s）与 desired 保留均按设计；但 App 子进程 `vd-engine` 与 `caffeinate` 仍为孤儿（与旧版同源；本次手工 TERM/KILL 清理后才重启，否则重启会有双虚拟屏/孤儿断言）。建议后续卡「崩溃后孤儿 vd-engine/caffeinate 清理」；本次交付如实说明。

实机验收记录回写本文与 [HANDOFF.md](../HANDOFF.md)，并回写 `goal-c728ed` / `goal-18b9e3` 的 done_when 证据。

## 7. 读数位（按场景取用）

| 读数 | 命令 / 位置 | 说明 |
|---|---|---|
| 应用状态 | `ClamAwake status` | 字段见 [ARCHITECTURE.md](ARCHITECTURE.md) §9（含 gate 五行）；`status` 会把未运行的 app 拉起 |
| 掌闸服务状态 | `status` 的 `gate_service`/`gate_lease`/`gate_pending`/`gate_last_result`/`gate_desired` | 飞行中以 `gate_pending=` 空 + 终态字段为准 |
| 服务 job | `launchctl print system/com.clamawake.gate` | 空闲退出后 print 可能失败；`gate_service=ready` 时探测会按需拉起 |
| 服务日志 | `/Library/Logs/ClamAwakeGate/gate.log`、`stdio.log` | `hold`/`release`/`disconnect-release`/`reconcile`/`pmset-write`/`client-rejected` 等；只追加不轮转 |
| state / pin | `/Library/Application Support/ClamAwakeGate/{state,pin}.plist` | `gate_owned`/`desired`/`updated_at`；pin 的 `client_cdhash`/`daemon_cdhash` |
| App 事件 | `~/Library/Logs/ClamAwake/shell.log` | `auto-stop`/`start-blocked`/`gate-confirm`/`gate-write`/`gate-lease-restored`/`gate-lease-lost`/`resume-denied`/`resume-deferred`/`gate-install` 等；ISO8601 前缀；只追加不轮转 |
| 虚拟屏 | `vd-engine list` | 保活中应有 1 行 `kya=yes`；停止/自动停止后应无 `kya=yes` |
| 系统闸 | `pmset -g \| grep -i SleepDisabled` | `1`=闸在，`0`=默认；也看 `status` 的 `sleep_guard` |
| 进程 | `pgrep -x vd-engine`、`pgrep -x caffeinate`、`pgrep -x ClamAwake`、`pgrep -lf com.clamawake.gate` | 自动停止后前两者应消失；测试时核对生产 app pid 不变；daemon 空闲退出后无进程是正常的 |
| 菜单表面 | 左键菜单（人工） | 顶部：真自动停止「上次自动停止：…」、预检拒开「上次未开启：…」、运行中倒计时剩余；残留闸警告 +「恢复系统睡眠默认」；「自动停止」子菜单；「掌闸服务」子菜单（状态/安装/修复/卸载）；电池档项 ready 时「任何情况都不睡（开关免密）」否则「（开关时需授权）」 |
| 屏幕分辨率守护 | `~/Library/Logs/ClamAwake/vd-engine.log` | 与自动停止/掌闸无关；排障显示拓扑问题时看 |

## 8. 不能声称的项

- **不是已发版**：截至 2026-12-29，0.4.0 未 push、未 tag、未发 Release；**已本地换装 0.4.0（15:21）、掌闸服务已安装并运行**（见 §6 B）；GitHub latest 仍为 v0.3.10 且资产只有 `ClamAwake-0.3.10.zip`（无 `install.sh`/`ClamAwake.dmg`），发 0.4.0 时须补齐资产（见 [DISTRIBUTION.md](DISTRIBUTION.md)）。
- **不是过夜验证**：三格过夜场景均待做；单测/e2e 只证明策略、进程、假闸、测试 host、**假引擎**与注入读数的路径，不证明真实 vd-engine 建屏/真实 pmset/真实弹窗。
- **真实弹窗/真实 pmset 写入已部分实机验证（非自动化覆盖）**：B 已实测一次真实管理员授权窗安装；D 已实测 App 内确认窗**允许**路径（start/stop/start）；G 已实测 `kill -9` 后真实 `pmset` 撤闸（≤0.25s）与重启后自动 hold。**取消/超时真窗、菜单点击/右键、自动停止真实场景、卸载/回退、手工 DMG 安装、复制/不匹配、伪造 resume 仍待实机点验**（e2e 覆盖状态机；不得写「A–N 全部实机通过」）。
- **服务 e2e 已收口且为假引擎版**：`gate-service-e2e.sh` **PASS=1016 / FAIL=0，场景 1–21 全绿**（单实例；含评审回归场景 20 C-2、21 I-1；e2e-dev 最终收尾读数确认 1016/0；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已加，并发 ABORT）；`gate-install-test.sh` **572/572**；`auto-stop-e2e.sh` **98 PASS / 0 FAIL**；自动化使用 `fake-engine.sh` 假引擎 stub，**不启动真实 `vd-engine`、不建虚拟屏**。**真实 vd-engine 建屏/`--mirror-main` 已在本轮实机验证**（display_id 5/6/7，D/G）；合盖 L3 仍只能由人合盖确认；不得把假引擎结论写成真实引擎已验；最终 DMG（15:00）与 App/daemon CDHash（`365d0487…`/`1edf5651…`）已核对一致。
- **App 被杀自动撤闸已实机验证（≤0.25s，目标 ≤2s）**：`kill -9` app pid 80835 后 `pmset SleepDisabled=0`、`disconnect-release … desired=kept`、`desired=true owned=false`；清理孤儿后重启自动 hold（`reason=resume`、无确认窗）。**真实重启/断电、daemon 被杀/被 bootout 对账、正常 quit 后不自动恢复仍未实机**（e2e 场景 10/11/19 与单测覆盖）。**已知限制（后续卡）**：SIGKILL App 后其子进程 `vd-engine`/`caffeinate` 仍为孤儿（本次手工清理后才重启；否则双虚拟屏/孤儿断言）。
- **不称「任何用户态程序都改不了睡眠开关」/「任何程序都不能关闸」**：同级用户进程仍可驱动 ClamAwake 本体（两拍+确认窗约束改闸命令；测试钩子只在测试签名副本生效——C-1 修复后 symlink/裸路径/改 Info.plist 不重签不激活；规则命令可间接触发自动停止）；关闭方向（杀 App/自动停止/卸载）是安全方向。ad-hoc 无 Developer ID，管理员授权无法密码学绑定载荷、in-app 安装/修复/卸载经管理员授权执行用户可写 App 内 `gate-service.sh`（已做 root 暂存/复验/内联卸载等纵深防御，残余风险见 [SECURITY.md](../SECURITY.md)）。
- **独立复评已通过（2026-12-29 14:48–15:12）**：评审记录「复评（修复后）」verdict：spec ✅ 通过（附发布前条件）/ 质量 approved；新增 Critical 0 / Important 0；上轮 C-1/C-2/I-1..I-5/M-1..M-6 全关闭；新增 Minor 3 + 测试观察 1 记 ledger（非阻断）。**发布前条件**：① 15:00 最终构建单实例全量复跑/核对 e2e、三面 grep 与 `readme` 输出，并在 docs 改为复评通过（**已完成**：202/572/1016/98；15:00 构建单实例复跑 1016/0 于 15:17（`/tmp/clamawake-e2e-final5.log`）、auto-stop 98/0；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效；`readme` 输出已核对）；② 用户在场实机验收 A–N（**部分完成**：B/D/G 已实测，C/E/F/H/I/J/K/L/M/N 与真窗取消/超时待点验）。**不得写「A–N 全部实机通过」**。
- **不得把 C-1/C-2 修复前的能力写成已验证**：`.resume` 票据/hold 前现读、四条件测试门禁等为评审修复后的要求，回归以已收口的 202/572/1016/98 与单测为准；C-1 的 symlink 负例未在 e2e 跑（由 `GateEnvironmentTests` 负例 + 复评独立隔离实证 + e2e 场景 1 静态断言覆盖），不得写成「e2e 已实跑 symlink 负例」。
- **不称「免公证/无拦截/可免右键」**：ad-hoc 首次打开仍需右键；Hardened Runtime 不等于公证。
- **回退环境（未安装/不可用/不匹配）没有崩溃自愈**：自动停止不自动撤闸、SIGKILL/崩溃/断电可能留残留；服务模式才有自动撤闸与对账。
- **低电量阈值在电池档不构成防过放保护**；热压力停止只卸载虚拟屏负载；通知 best-effort 不保证显示。
- **不称「与 LidKeep/手工 pmset 可同时用」**：`pmset -a disablesleep` 是独占资源（hold/release 会接管所有权并互相覆盖）。
- **不称「任意 pmset/命令可经特权服务执行」**：daemon 只有 hold/release/state 与固定三条 pmset 调用。
- **README 的 L3 结论（合盖后机器没睡）仍只能由人合盖确认**；`protecting=yes` 只到 L2。`--selftest` 本轮未跑（自动化改用假引擎，不建真实虚拟屏）；CUA 真点菜单未做。
- **不称「未验证的实机读数已通过」**：最终构建/DMG 静态与自动化回归已收口（202/572/1016/98，假引擎版），独立复评已通过（附发布前条件）；**实机 B/D/G（允许路径/App 被杀）已实测**；C/E/F/H/I/J/K/L/M/N 与真窗取消/超时待点验——不得把部分实机写成 A–N 全部通过。
- **不把复评通过或本地换装写成发布完成**：复评通过的是修复后的安全/契约与质量；已本地换装 0.4.0（15:21）并部分实机验收，但**未 push、未 tag、未发 Release**（发版待用户决定）；实机 A–N 未全部完成。
- **不把 SIGNAL 级/瞬时现象写成稳定结论**：装机后首次 `status` 曾 `gate_service=unavailable`（冷启动竞态观察；随后 ready、空闲退出后冷启动 0.56s）；未复现，记为观察。

## 9. 本轮未覆盖 / 后续验收

- §6 实机验收**剩余项**：C 菜单点击/右键（待用户顺手点验）、E `mode`/`quit` 真窗、F 其他命令逐项、H 自动停止真实场景、I 真实重启/断电、J 卸载/回退、K 手工 DMG 安装、L 复制/不匹配、M 卸载后清理、N 伪造 resume；真窗取消/超时；G 的 daemon 被杀/bootout 与正常 quit 后不自动恢复。B/D（允许路径）/G（App 被杀 + 自动恢复）已实测。
- **后续卡**：崩溃后孤儿子进程 `vd-engine`/`caffeinate` 清理（SIGKILL App 后遗留，本次手工清理）。
- **观察**：装机后首次 `status` 的 `gate_service=unavailable` 冷启动竞态（随后 ready；空闲退出后冷启动 0.56s 正常）；若复现可考虑提高 idle 超时/常驻。
- 复评新增 Minor ledger（非阻断）：Minor-1 `.defer` 重试不触发（仍 fail-closed）；Minor-2 in-app verify 用原用户路径 hash（safe-fail）；Minor-3 测试装置并发互踩（已加单实例锁 `/tmp/clamawake-gate-e2e.lock`）；Minor-4 in-app 安装清闸（安全方向，§17.5 已登记）。上轮 M-1..M-6 已全关闭。
- 三格过夜实机（§5）；合盖/开盖、锁屏/勿扰下通知与菜单可见性；系统时间/NTP 跳变与系统睡眠对倒计时的实测影响。
- 真实 vd-engine 建屏 / `--mirror-main`：自动化已改用 `fake-engine.sh` 假引擎（避免测试 App 与生产虚拟屏并存触发 macOS ColorSync/WindowServer 泄漏卡死；本次测试期间触发过一次、重启恢复）；实机虚拟屏测试只在用户在场、无生产虚拟屏或可重启的时段做。
- `--selftest`（待生产空闲后补测并记录）；CUA 真点菜单。
- 回退模式崩溃残留自愈不在本期；服务模式下真实重启/断电/电池耗尽后的对账现场（I）待实机。

## 10. 三面一致性核对（`readme` / SKILL / README For AI agents）

三面必须同向的关键词：`确认窗`、`无需输入管理员密码`、`needs_user_auth`、`gate_service`、`gate_lease`、`gate_pending`、`gate_last_result`、`gate_desired`、`desired`、`resume-denied`、`伪造 resume`、`quit 后不自动恢复`、`卸载`、`回退`。核对方法与实测计数见本节末（2026-12-29 已回填）：

```sh
# 运行时面（AgentReadme.swift）：
dist/ClamAwake.app/Contents/MacOS/ClamAwake readme > /tmp/clam-readme.txt
# 文件面：skills/clamawake/SKILL.md、README.md「For AI agents」节、README.en.md「For AI agents」节
for kw in '确认窗' '无需输入管理员密码' 'needs_user_auth' 'gate_service' 'gate_lease' 'gate_pending' 'gate_last_result' 'gate_desired' 'desired' 'resume-denied' '伪造 resume' 'quit 后不自动恢复' '卸载' '回退'; do
  printf '%s\treadme=%s\tskill=%s\treadme-AI=%s\n' "$kw" \
    "$(grep -c -- "$kw" /tmp/clam-readme.txt)" \
    "$(grep -c -- "$kw" skills/clamawake/SKILL.md)" \
    "$(awk '/^## For AI agents/{f=1} f' README.md | grep -c -- "$kw")"
done
```

**本轮回填结果（2026-12-29 复评后最终；`ClamAwake readme` 76 行 / `skills/clamawake/SKILL.md` / README.md「For AI agents」节；AgentReadme.swift 于 14:55 按评审修复后口径更新，三方已同步）**：

| 关键词 | readme（运行时） | SKILL | README AI 节 | 同向结论 |
|---|---|---|---|---|
| 确认窗 | 14 | 17 | 17 | 一致（服务模式 App 内确认窗；回退模式管理员授权窗） |
| 无需输入管理员密码 | 2 | 4 | 3 | 一致（确认窗措辞；回退模式写明需输密码） |
| needs_user_auth | 3 | 2 | 2 | 一致（两拍首拍 exit 5） |
| gate_service | 3 | 6 | 12 | 一致（ready/not_installed/unavailable/mismatch + 回退） |
| gate_lease | 6 | 9 | 10 | 一致（held/none） |
| gate_pending | 5 | 7 | 5 | 一致（confirm/apply/空；飞行中快照） |
| gate_last_result | 11 | 10 | 9 | 11/10/9 均覆盖 applied/cancelled/timeout/failed/空 |
| gate_desired | 4 | 8 | 10 | 一致（yes/no/unknown；只读判读口） |
| desired | 10 | 14 | 13 | 一致（auto-resume 唯一授权在 root state） |
| resume-denied | 2 | 2 | 3 | 一致（desired=false 伪造 resume → 清键、拒开） |
| 伪造 resume | 1 | 1 | 1 | 一致（明确写「伪造 resume 无效」） |
| quit 后不自动恢复 | 1 | 1 | 1 | 一致（服务模式；回退模式旧行为另写） |
| 卸载 | 2 | 5 | 8 | 一致（菜单 / `install.sh --uninstall`；先卸载服务再删 App） |
| 回退 | 11 | 17 | 20 | 一致（unavailable/mismatch/not_installed 自动回退密码路径） |

**英文镜像（README.en「For AI agents」节计数；与中文语义同向，因措辞不同计数不逐项相等）**：`confirmation window` 17、`no admin password` 2、`two-round` 13、`two rounds` 2、`no auto-resume after quit` 1、`forging resume` 1、`uninstall` 8、`fallback` 17、`desired` 13、`resume-denied` 3、`gate_service` 12、`gate_lease` 10、`gate_pending` 5、`gate_last_result` 9、`gate_desired` 10。

**人工核对结论（2026-12-29 复评后重跑）**：三面同向——安装一次授权/两拍/确认窗（服务）与密码窗（回退）/`mode`·`quit` 纳入两拍/取消语义/新 status 五行/自动停止与崩溃双态/`desired` 自动恢复（伪造 resume 无效、quit 后不自动恢复）/卸载回退/测试门禁均一致；未发现「无守护进程」「mode/quit 不进两拍」「回退模式崩溃自愈」「自动停止一律不撤闸」等旧口径残留（旧句已按双态改写）。**三面已同步（原 AgentReadme 差异已解除）**：`AgentReadme.swift` 于 14:55 同步（四条件代码签名门禁、升级仅旧 state `desired=true && gate_owned=true` 自动恢复、旧 0.3.11 首次升级/plugged/残留闸/App 未运行不自动恢复并清本地键、C-2 票据/现读/重试、I-1 重连中 CLI 取消继续、install.sh 新 prompt 语义），`ClamAwake readme` 现 76 行；上表计数已按新 `readme` 重跑（`确认窗`/`gate_pending`/`gate_desired`/`desired`/`resume-denied` 计数因新增说明变化），与 SKILL、README AI 节同向。措辞差异（如确认窗文案在 SKILL/README 的展开程度不同）属合法表述差异，不改变契约。

## 11. 独立评审与复评记录位（2026-12-29）

| 项 | 记录 |
|---|---|
| 评审记录（首轮） | `评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`（2026-12-29 14:00）：spec 合规 ❌ 不合规；质量 needs-fixes；Critical 2（C-1、C-2）+ Important 5（I-1..I-5）+ Minor 6（M-1..M-6）；**复评（修复后）14:48–15:12 已通过（见下行）** |
| 修复实施 | task-9（app-dev）/ task-10（scripts-dev）：C-1 四条件代码签名门禁、C-2 票据+hold 前现读+重试重评、I-1 重连中 CLI 取消不终止重连、I-2 root 自读旧 state 计算 `resume_desired`（旧参数退役）、I-3 root 暂存/复验/内联卸载、I-4 安装/升级/卸载清残留闸并核 `SleepDisabled=0`、I-5/M-6 文档机制更正、M-1/M-2/M-3/M-4/M-5；记录见设计单 §17.5 与 HANDOFF 0.4.0 段 |
| 回归与最终读数（复评后最终） | `swift test` **202/202**（App 105 + Gate 97）；`gate-install-test.sh` **572/572**（含 prompt_text 新断言/内联卸载新语义；复评独立复跑 572/0）；`gate-service-e2e.sh`（假引擎）**PASS=1016 / FAIL=0，场景 1–21**（15:00 最终构建单实例复跑 1016/0，`/tmp/clamawake-e2e-final5.log` 15:17；auto-stop 98/0；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效；复评独立复跑 1016/0）；`auto-stop-e2e.sh` **98/0**（15:00 构建复跑）；**最终构建 15:00**：App CDHash `365d0487d913bb85f3ce416a579274e212d43817`、daemon `1edf5651ff46899ac8f1c9038dd4397a61375073`；DMG 15:00 重建、`hdiutil verify` VALID、DMG 内 App/daemon == dist；生产零影响：`SleepDisabled=1`、pid 1640/1645、`/Applications` 与 `/Library`、真实 shell.log 未变、ColorSync profiles 238 未增。C-1 负例由 `GateEnvironmentTests` + 复评独立隔离实证 + e2e 场景 1 静态断言覆盖（e2e 不跑 symlink 实机负例）。**旧 476303c4…/f5c121b9… 仅历史注记** |
| 复评（2026-12-29 14:48–15:12） | **通过**：评审记录「复评（修复后）」——spec 合规 ✅ **通过（附发布前条件）**；质量 **approved**（Minor 记 ledger）；新增 Critical **0** / Important **0**；上轮 C-1、C-2 关闭，I-1/I-2/I-4/I-5 关闭，I-3 可修部分关闭（ad-hoc 残余已登记），M-1..M-6 全关闭；**新增 Minor 3 + 测试观察 1**（Minor-1 `.defer` 重试不触发但 fail-closed；Minor-2 in-app verify 用原用户路径 hash safe-fail；Minor-3 测试装置并发互踩→单实例锁；Minor-4 in-app 安装先清闸属旧 §6.5「闸不中断」的行为变化，安全方向）；**C-1/C-2 独立隔离实证在新构建 `365d0487…` 上通过**；发布前条件：① 15:00 构建单实例全量 e2e 复跑与 docs 回填（**已完成**：单实例复跑 1016/0（`/tmp/clamawake-e2e-final5.log` 15:17）、auto-stop 98/0；docs 已回填）；② **剩余**：用户在场实机验收 A–N |
| 实机验收（2026-12-29 15:21–15:26，用户在场） | **部分完成**：A（构建/安装位 CDHash `365d0487…`）、B（15:21 `install.sh` 两拍 + 一次管理员授权，`resume_desired=0`、清残留闸 `SleepDisabled=0`、状态 `gate_service=ready`/`protecting=no`/`gate_desired=no`）、D（允许路径：start/stop/start 两拍 + 确认窗点击、无管理员密码窗；快照 `gate_pending=apply`→终态 `applied`/`held`/`gate_desired`）、G（`kill -9` App ≤0.25s 撤闸、`disconnect-release … desired=kept`、清理孤儿后 `resume-allowed`+`hold reason=resume` 自动恢复无确认窗）实测。**待点验**：C 菜单、E mode/quit、F 其他命令、H 自动停止真实场景、I 重启/断电、J 卸载回退、K 手工 DMG、L 复制/不匹配、M 卸载后清理、N 伪造 resume、真窗取消/超时。**观察**：装机后首次 status `unavailable` 冷启动竞态（0.56s 正常）；**已知限制**：SIGKILL 后孤儿 vd-engine/caffeinate（后续卡）。已换装 0.4.0；未 push/未 tag/未 Release |
