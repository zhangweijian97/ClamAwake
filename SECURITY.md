# 安全边界与漏洞报告

> 适用版本：0.4.0（2026-12-29，开关免密 B；含独立评审 C-1/C-2/I-1..I-5 修复；**复评已通过**：spec ✅ 通过（附发布前条件）/ 质量 approved，新增 Critical 0 / Important 0，上轮全关闭，新增 Minor 3 + 测试观察 1 记 ledger，见 `评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`「复评（修复后）」14:48–15:12）。本文写两条改闸路径的真实边界，不夸大：**服务模式**（已安装 root 掌闸服务 `com.clamawake.gate`，开关免密、确认窗点允许）与**回退模式**（未安装 / 不可用 / 协议不匹配时自动回到 0.3.11 的管理员密码路径）。机制细节见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)，验收见 [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md)，分发见 [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md)，评审发现/修复/复评见 `评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`。

## 1. 权限模型（0.4.0 双态）

- **服务模式**：安装掌闸服务后，系统级禁睡闸（`pmset -a disablesleep`）的唯一写入者是 root LaunchDaemon `com.clamawake.gate`——二进制 `/Library/PrivilegedHelperTools/com.clamawake.gate`（root:wheel 755），plist `/Library/LaunchDaemons/com.clamawake.gate.plist`（root:wheel 644；`RunAtLoad=true`、`KeepAlive{SuccessfulExit:false}`、`MachServices` 按需拉起、空闲退出）。它只接受三种消息：`hold` / `release` / `state`（JSON over NSXPC）。**没有任何执行命令或传 pmset 参数的入口**：pmset 参数写死在 daemon 代码里（`-a disablesleep 1` / `-a disablesleep 0` / `-g` 只读）。
- App 以当前登录用户身份运行（登录项 `SMAppService.mainApp`）；服务模式下 App 只做 `pmset -g` 只读读取与经服务的 hold/release/state，**不自己执行 pmset 写入**。
- **回退模式**（未安装 = `not_installed` / 服务不可达、被拒 = `unavailable` / 协议版本不等 = `mismatch`）：行为等同 0.3.11——管理员授权只出现在 `osascript … with administrator privileges` 执行 `pmset -a disablesleep 1/0`。读取 `pmset -g`、电量/热压力读数不需要授权。入口探测对 `unavailable` 会短重试一次（总 ≤ ~1.15s），降低 daemon 空闲退出后冷启动的误回退（评审 M-3）。
- **安装 / 升级 / 重钉 / 卸载服务需要一次管理员授权**（系统密码窗，由 `osascript do shell script … with administrator privileges` 调 `gate-service.sh` 完成整条 root 事务；`install.sh --uninstall` 改走固定内联 root 命令，不执行用户可写 App 内的脚本）。`install.sh` 与 `install.sh --uninstall` 也是两拍（首跑只预告、退出码 5；转达后 5 分钟内重跑才弹这一次管理员授权窗）；菜单点击即用户在场，直接弹管理员授权窗，不走两拍。
- 安装落盘与权限见 §2；服务被卸载后 App 立即回到回退模式（`gate_service=not_installed`）。

## 2. 身份机制与安装落盘（ad-hoc + Hardened Runtime + SecCode/CDHash）

- App 主可执行体、内嵌 daemon、`vd-engine` 均以 `codesign --force --sign - --options runtime` 签名（ad-hoc + Hardened Runtime；无 Developer ID / Team / 公证）。
- 安装时 root 脚本对**已复制到 root 属主暂存区**的 App 与 daemon 校验签名/runtime/identifier/版本，并把 CDHash 写入 root 属主的 pin 文件 `/Library/Application Support/ClamAwakeGate/pin.plist`（root:wheel 644，目录 755）。pin 记录 `protocol_version`、`client_identifier`/`client_cdhash`、`daemon_identifier`/`daemon_cdhash`、版本与安装审计字段（`client_path` 仅诊断、不强制——不钉路径）。
- **机制更正（评审 I-5）**：**改 Info.plist 或改页内容不会改变 CDHash**（CodeDirectory 未变）；这类未重签的改动被拒，是因为 **SecCode 有效性/资源封条校验失败**（`codesign --verify` 失败），不是 CDHash 变了。**重签**（改了内容/Info.plist 后重新签名）才会改变 CDHash/签名。生产 daemon 准入 = **SecCode 进程有效性 + pin 的 identifier + CDHash**（listener 级 `setConnectionCodeSigningRequirement("identifier \"com.clamawake.app\" and cdhash H\"<client_cdhash>\"")` + delegate 内 Security.framework 同等校验兜底；拒绝 root 自身连接 `effectiveUserIdentifier != 0`；连接数上限 16）。daemon 启动自检自身 CDHash == `pin.daemon_cdhash`；pin 非法或自检失败记日志退出（不进重启循环；启动对账先于自检完成，安全态优先）。
- **App 侧验服务**：按 pin 的 `daemon_identifier`/`daemon_cdhash` 用 `setCodeSigningRequirement` 锁定服务。**改了内容/Info.plist 不重签 → SecCode 校验失败被拒；重签或换构建 → CDHash/签名变化、pin 不匹配被拒**（App 侧体现为 `gate_service=unavailable`，回退管理员密码路径）。**同一构建复制/移动到别处（含 symlink 启动）**：SecCode 有效且 CDHash 相同 → 仍可被 daemon 准入（不钉路径的设计取舍）；但 symlink/裸路径启动时 `Bundle.main.bundleIdentifier == nil`，**测试钩子门禁不生效**（见 §7，评审 C-1 修复）。**重钉必须再走一次管理员授权**。
- **安装/卸载加固（评审 I-3，纵深防御）**：`gate-service.sh` 在 `mktemp -d` 的 root 属主随机暂存区（生产 `/private/var/tmp`，700；测试映射到 test-root）内先整包复制 App/staged App，对 root 属主副本验签（签名/runtime/identifier/版本/CDHash），daemon 落盘前再对「实际将落盘」的 root 副本复验；`replace` 的备份/换位全部在该暂存目录内完成（不再在 `/Applications` 下用可预测的 `.new.$$`/`.old.$$`）；`install.sh --uninstall` 用固定内联 root 命令并核对关键路径已删、`SleepDisabled=0`、无残留 job/进程（不再执行 App 内 `gate-service.sh`）；`install.sh` 不按进程名 `pgrep`，App 停止由 root 按可执行路径锚定（`^/Applications/ClamAwake[.]app/Contents/MacOS/ClamAwake`）完成。
- **残余风险（ad-hoc 无 Developer ID；如实写）**：**in-app 安装/修复/卸载仍会由 root 经管理员授权执行来自用户可写 App 的 `gate-service.sh`**（`install.sh` 自身同理）；同用户进程若在用户授权前篡改 App/脚本，可影响安装——在无 Developer ID 下**未以密码学方式解决**。已做的是上述纵深防御：用户可写载荷的重新校验、root 属主暂存、换位隔离、实际落盘副本复验、固定内联卸载命令、结果核对。管理员授权窗无法密码学绑定到载荷；不声称「安装不可篡改」。将来 Developer ID + 公证另立卡。
- **安装落盘清单**：`/Applications/ClamAwake.app`（console user:admin，含 `Contents/Resources/Gate/{com.clamawake.gate,gate-service.sh}`）；`/Library/PrivilegedHelperTools/com.clamawake.gate`（root:wheel 755）；`/Library/LaunchDaemons/com.clamawake.gate.plist`（root:wheel 644）；`/Library/Application Support/ClamAwakeGate/{pin,state}.plist`（root:wheel 644，目录 755）；`/Library/Logs/ClamAwakeGate/{gate,stdio}.log`（root:wheel 644，目录 755）。不使用证书/钥匙串。

## 3. 信任边界（不夸大；含评审 C-1/C-2 修复后的边界）

- 装好之后，**同级用户进程不能直接调用 daemon**（SecCode 有效性 + pin 的 identifier+CDHash 校验拒绝），不能直接写 pmset（需 root），**改 App 内容/Info.plist 不重签会被 SecCode 校验拒绝、重签/换构建会因 pin/CDHash 不匹配被拒**；重新钉必须再走一次管理员授权。
- **同级用户进程仍可以运行/驱动 ClamAwake 本体**（CLI、复制同一构建、拉起 App）：会改闸的直接命令（`start`/`stop`/`toggle`/`mode`/`quit`）仍受两拍 + 确认窗（服务模式）或两拍 + 管理员密码窗（回退）约束；**测试钩子（确认窗自动应答/假引擎/假闸）只在测试签名副本生效**（§7，评审 C-1 修复后：symlink/裸路径/nil bundle id 启动真构建不激活任何钩子），不再能被用来绕过确认窗；不直接改闸的规则命令（`countdown`、`battery-stop` 等）可间接触发自动停止 → 服务模式自动撤闸；菜单动作是 App 自身行为、不弹确认窗。
- **伪造 resume 已封堵（评审 C-2 加固后）**：服务模式启动恢复、失联重连、adopt 的唯一授权凭证是 root 属主 `state.plist` 的 `desired`；本地 `resumeKeepAliveOnLaunch` / `keepAliveMode` 只是提示。`.resume` 决策携带**票据**（绑定 decision/mode/路径/desired），**真正 hold 前现读 daemon `state.desired`，非 true 不 hold**；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；回退路径（fallback）不转成服务路径无确认 hold（仍走 osascript 密码窗）；2.5s 重试每次重新评估 desired/mode。`desired=false` 时伪造本地键不产生 hold、不弹闸、不弹确认窗，App 清本地键并记 `resume-denied reason=desired-false`。`desired` 只在显式 hold 成功（确认窗允许 / 菜单开启 / 已核 desired=true 的启动恢复或重连 / adopt）后为 true；显式 release（stop / quit / 自动停止 / mode plugged / 引擎收尾 / 回滚 / 卸载前；即使未持租约也发 release-sweep）置 false；断连、daemon 崩溃重启、开机对账**不清** desired（保留给自动恢复）；state 损坏按 false 安全方向写回。`status` 的 `gate_desired=yes|no|unknown` 只读用于判读。
- **升级/安装不再依赖用户态 status 决定自动恢复（评审 I-2）**：`--was-gate-on`/`--desired`/`--resume-desired` 退役为兼容参数（校验后忽略）；root 事务自行读旧 root `state.plist` 与实际 `pmset`：`resume_desired=1` 仅当旧 state 有效且 `desired=true` 且 `gate_owned=true`（存在经授权的活跃闸持有）；旧 0.3.11 首次升级（无 state）、残留闸、仅 plugged、App 未运行、state 损坏 → `resume_desired=0`。`resume_desired=0` 时 `install.sh` 删除本地 `resumeKeepAliveOnLaunch` 键、不自动拉起保活，由用户手动开启（菜单点击或 CLI 两拍+确认窗）。
- **关闭方向是安全方向**：任意同级进程仍可让闸关闭——杀 App/daemon（内核断连释放）、写 `countdown`/`battery-stop` 间接触发自动停止（服务模式自动撤闸）、跑卸载；这些只会把系统恢复默认睡眠（显式 release 还会把 desired 置 false），不构成静默开闸。直接 `stop`/`quit` 仍需两拍 + 确认窗。这是「AI 通道好用」的既有授权边界，不当作漏洞，但如实写明。
- **不要声称**「任何用户态程序都改不了睡眠开关」「任何程序都不能关闸」「安装载荷不可篡改」；也不要声称回退模式有崩溃自愈。

## 4. 两拍、确认窗与自动恢复门

- **两拍**：CLI 中会改闸的 `start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit`，首跑不执行、不弹窗——stdout 输出 `needs_user_auth=yes` 与 `prompt_text=`、退出码 5；5 分钟内重跑同一命令才执行并弹窗。标记 `authAnnouncedAt`/`authAnnouncedAction` 均须存在且 **`authAnnouncedAction` 精确等于该 request 字符串**；**没有 action 记录视为未预告**（评审 M-2 去掉通配；`install.sh` 写精确 action）。预检拒开的 `start` 不弹窗、不进两拍，并清掉旧标记（条件恢复后必须重新从 `exit 5` 开始）。`battery-stop`、`thermal-stop`、`countdown`、`status`、`login`、`readme`、`help` 永不进两拍。`toggle` 的真实路径在确认窗与 `gate-confirm` 日志里保留 `source=toggle`（评审 M-1）。
- **服务模式第二拍**弹 App 内确认窗（NSAlert：标题 + 说明 + 「允许」/「取消」，120 秒未选择视为取消；窗口置前，`gate_pending=confirm` 可观测）——**点「允许」即可，无需输入管理员密码**。`prompt_text` 写明是「确认窗…无需输入管理员密码」还是回退模式的「管理员授权窗…输密码」。允许后执行前复验前置条件（含 `preflightOK`，评审 M-5）；hold 失败回复会更新 `gate_desired`。
- **取消/超时 = 不改闸**：开启类回滚保活（`phase=stopped`、`resumeKeepAliveOnLaunch=false`）；关闭类保持原状（运行中继续、残留态仍停）；`mode` 整个换档不生效；`quit` 不退出（服务模式）；回退模式 `quit` 取消仍照退（0.3.11 旧行为）。**重连期间**的 CLI `stop`/`mode`/`quit` 确认被取消：不终止正在进行的重连（重连继续恢复租约/保护，`gate_pending=apply` 不卡死，评审 I-1）；只有确认允许后实际撤闸/换档/q 退出才取消重连。取消/超时/结果经 `gate_last_result` 与 `shell.log` 判读。菜单/右键/自动停止/启动恢复/退出收尾不弹确认窗。
- **自动恢复门（服务模式）**：启动恢复/失联重连/adopt 前现读 daemon `state.desired`；battery 档仅当 `desired=true` 才自动 hold（不弹确认窗）；`desired=false` → 不启动、不 hold、清本地键；`desired` 读取失败 → fail-closed（不自动启动、保留本地键、记 `resume-deferred reason=desired-unknown`）。`.resume` 的票据与 hold 前现读见 §3（评审 C-2）。quit/stop/自动停止/mode plugged 后 desired=false → 重启不自动恢复（需手动开启）。**换装/安装**：root 只在旧 state 有效且 `desired=true` 且 `gate_owned=true` 时接续 `resume_desired=1`（此时自动恢复 battery 保活）；否则 `resume_desired=0` → 清本地 resume 键、不自动恢复（旧 0.3.11 首次升级、plugged 保活、残留闸、App 未运行均如此，需手动开启）。回退模式无 desired 概念，沿用本地键旧行为（但升级后因本地键被删，也不会自动恢复）。
- **状态字段**：`status` 追加只读 5 行 `gate_service` / `gate_lease` / `gate_pending` / `gate_last_result` / `gate_desired`；`gate_pending` 非空（`confirm`/`apply`）时 `status` 是快照，落定后以 `protecting`/`sleep_guard`/`gate_lease`/`mode` 终态判读。

## 5. 自动停止、崩溃与自愈、安全态（双态）

- **服务模式**：自动停止触发时 App 直接发 release（即使未持租约也 release-sweep）→ 闸 off、desired=false、无残留，不弹确认窗；release 失败记 `auto-release-failed` 并重试 1 次，仍失败保留 `gate_owned=true` 待下次 release/daemon 对账并显示残留警告。**App 崩溃/被杀** → 内核断连 → daemon 递减租约，归零即撤闸（目标 ≤2 秒；集成/实机读数见 ACCEPTANCE），desired 保留 true 供自动恢复；**daemon 崩溃/被杀** → launchd 重启 → 启动对账把 owned 的闸置 0（desired 保留）→ App 4 秒内重连（`interruptionHandler`/`invalidationHandler` 同走失效），仅 desired=true 才重新 hold，否则回滚保活并尽力 release；**App+daemon 同时死/断电/重启** → 开机 `RunAtLoad` 对账撤闸（desired 保留）。state 损坏按 owned 撤闸、desired 按 false 写回；state 缺失且闸 on 时不认领外部闸。
- **安装/升级/卸载安全态（评审 I-4，与设计 D11/§6.3 对齐）**：`install`/`replace` 的撤闸判据含**实际 `pmset` 读数 `SleepDisabled=1`** 或旧 `state.gate_owned=true`（state 损坏按 owned）→ 先 `pmset 0` 并核对；`verify_installation` 核对实际 `SleepDisabled=0`（期望 0）；`uninstall` 也核对 0。即旧 0.3.11 崩溃/自动停止残留闸（无 state 或 owned=false、App 未运行）在升级时也会被清掉，不会被新服务保留为残留。
- **回退模式**：保留 0.3.11 边界——**不自动撤闸、没有崩溃自愈**；`SIGKILL`、崩溃、断电、强制关机可能留下残留闸（虚拟屏随引擎进程消失、`caffeinate` 随进程退出），由菜单「恢复系统睡眠默认」出口、下次手动 `stop`/`quit` 或用户手动 `sudo pmset -a disablesleep 0` 收。
- 已知极端窗口（回退模式）：电池档补闸授权提示在途时触发自动停止、用户稍后允许 → 引擎已停、闸残留（`protecting=no` + `sleep_guard=on`），按不回退自愈边界由菜单出口收。
- **低电量阈值在电池档不构成防过放保护**；热压力停止只卸载虚拟屏负载、不保证散热。服务模式自动停止会撤闸，但同样不保证电池不再下降。

## 6. 与其它睡眠工具 / 手工 pmset 的边界（独占声明）

- 本服务把 `pmset -a disablesleep` 当作**独占资源**：安装服务后，`hold` 会把闸置 1（即使别处已置 1 也接管所有权），`release` 在租约计数归零时会把闸置 0（即使原本是别处设的）。**不要同时用 LidKeep 或手工 `pmset` 改写同一开关**；同时用导致的互相覆盖不在本期处理，后果（闸被对方改/被我们撤）自行承担。
- 手工急救（需管理员）：`sudo pmset -a disablesleep 0`；彻底移除服务与恢复默认睡眠的完整命令见 [docs/MAINTENANCE.md](docs/MAINTENANCE.md) 的「掌闸服务运维与排障」节（卸载前先让 ClamAwake 停止保活）。

## 7. 测试钩子门禁（全部 `CLAMAWAKE_TEST_*`；评审 C-1 修复后四条件）

- **四条件（代码签名身份绑定，不再只靠 bundle id 字符串）**：全部 `CLAMAWAKE_TEST_*` 仅当以下四条同时成立才生效——(a) `CLAMAWAKE_TEST_PORT` 非空；(b) `Bundle.main.bundleIdentifier` **非 nil** 且 ≠ `com.clamawake.app`；(c) 本进程代码签名 identifier（`SecCodeCopySelf` → `kSecCodeInfoIdentifier`）**等于** `Bundle.main.bundleIdentifier`；(d) 代码签名 identifier ≠ `com.clamawake.app`。实现为 `TestEnvironment.evaluate` 纯函数 + 启动时单次求值，所有读取点统一经它（禁止裸读 `ProcessInfo.environment`），`GateEnvironmentTests` 逐项核对。
  - **symlink/裸路径启动真构建**（bundle id=nil）→ 钩子不生效；**改 Info.plist 不重签**（codeID=生产 id）→ 不生效；**生产安装的 App** → 全部忽略（含 `CLAMAWAKE_TEST_PORT` 本身）。测试副本改 bundle id 并重签 runtime 后 `codeID == bundleID` → 生效（测试副本仍因 CDHash 不同/requirement 不同而连不上生产 daemon；生产 App 也不认测试服务）。
- **覆盖范围（12 个变量，`TestEnvironment.Key.all`）**：PORT / SLEEP_GUARD / LOG_DIR / BATTERY_PERCENT / ON_BATTERY / THERMAL / ENGINE_PATH / ENGINE_FAKE_RUNNING / GATE_SERVICE / GATE_PIN / GATE_FILE / GATE_CONFIRM。
- **假引擎与真实虚拟屏**：自动化集成（`gate-service-e2e.sh`/`auto-stop-e2e.sh`）用 `CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` + `CLAMAWAKE_TEST_ENGINE_PATH` 指到 `GateTestSupport/fake-engine.sh` 假引擎 stub，**不启动真实 `vd-engine`、不建虚拟屏、不调 CoreGraphics/WindowServer**；fake 模式缺 `ENGINE_PATH` 即失败、**绝不回退 bundled 真实 `vd-engine`**；`CLAMAWAKE_TEST_ENGINE_PATH` 在测试下优先于 App 内 bundled 引擎（生产 id 下不生效）。测试 App 若起真实 `vd-engine`/`--mirror-main` 与生产虚拟屏并存，可能触发 macOS ColorSync/WindowServer 泄漏卡死——自动化禁止创建真实虚拟屏；实机虚拟屏测试只在用户在场、无生产虚拟屏或可重启的时段做。
- **验签不跳过**：测试连接仍受真实 SecCode/CDHash requirement 约束，没有「跳过验签」开关。生产 daemon **不读任何环境变量**；`ClamAwakeGateTestHost` 只用显式命令行参数，不入 App/DMG。
- **不要在生产安装环境设置 `CLAMAWAKE_TEST_*`**：这些是测试接缝，不是用户配置。其中 `CLAMAWAKE_TEST_SLEEP_GUARD` 是假闸（不读写真实 pmset、不弹 osascript）、`CLAMAWAKE_TEST_GATE_CONFIRM` 是确认窗自动应答（`allow`/`cancel`/`timeout`，仍走同一结果/日志/状态机分支）、`CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` 是假引擎模式。以生产构建代码签名身份运行时这些变量都不生效（门禁在代码层）；仍不应写进 LaunchAgent、wrapper 或用户环境。
- `install.sh` 另有测试接缝 `CLAWAKE_INSTALL_APP`（已安装 App 路径）与 `CLAWAKE_SYSTEM_ROOT`（把 `/Library` 查重映射到测试根目录），只供 `gate-install-test.sh` 使用；`gate-service.sh --test-root <dir>` **仅当 `id -u != 0` 时接受**（root 下拒绝），生产调用永不传。

## 8. 数据、日志与网络

- **无数据收集、无遥测、无上传**：应用不包含网络请求代码，不读取用户文档；唯一网络动作是 `install.sh` 从 GitHub Releases 下载 DMG。
- 服务数据：`/Library/Application Support/ClamAwakeGate/{pin,state}.plist`（pin 含 CDHash/版本/安装审计；state 含 `gate_owned`、`desired`、`updated_at`）与 `/Library/Logs/ClamAwakeGate/{gate,stdio}.log`。日志只含事件字段（pid、租约计数、闸状态、desired、pmset 结果、错误码），不含用户内容与密钥；`gate.log` 权限 root:wheel 644。App 侧日志 `~/Library/Logs/ClamAwake/shell.log`（本机，只追加）。
- **卸载服务**：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」或 `sh install.sh --uninstall`（两拍 + 一次管理员授权）会清理 `/Library/LaunchDaemons/com.clamawake.gate.plist`、`/Library/PrivilegedHelperTools/com.clamawake.gate`、`/Library/Application Support/ClamAwakeGate/`、`/Library/Logs/ClamAwakeGate/`，并先把闸恢复为 0、核对删除与 `SleepDisabled=0`。App 的 UserDefaults 与 `shell.log` 保留（App 未卸载）。**把 App 拖进废纸篓不会删除 root 文件**——卸载 App 前先卸载掌闸服务；漏删时 daemon 无租约、空闲退出、不持有闸（安全），但 `/Library` 文件仍在，可用维护文档的急救命令清理。
- **安全态是「睡」**：任何不确定（daemon 启动、state 损坏、重启、安装/升级清残留、失败回滚、卸载）都把 `disablesleep` 恢复为 0；开启侧失败回滚保活。

## 9. 给用户与智能体的安全约束

- **不要用 `xattr -d com.apple.quarantine` 清隔离标记**：首次打不开时让用户右键 ClamAwake → 打开（或在系统设置 → 隐私与安全性里允许）。
- **不要 `kill` 别人的 `vd-engine` 进程**：可能是菜单栏应用、DSH 插件或另一工具持有的虚拟屏；先 `vd-engine list` 与 `pgrep` 核对归属。
- **不要自行 `sudo pmset`**，除非用户明确要求并按菜单/文档指引操作；装好掌闸服务后不要同时用 LidKeep 或手工 `pmset` 改同一开关。
- **不要在生产环境设置 `CLAMAWAKE_TEST_*`**；不要在安装前手工改 App 内容（未重签会被 SecCode 校验拒绝，重签会因 pin/CDHash 不匹配被拒）。
- 卸载掌闸服务优先走菜单或 `install.sh --uninstall`；不要手工只删其中一个文件（会留下不匹配状态，菜单「修复掌闸服务（重新授权）…」或重装可修）。

## 10. 漏洞报告

- 发现安全问题请**优先通过仓库私密渠道联系维护者**（例如 GitHub 仓库的 Security Advisories 私密报告；若该入口不可用，用维护者公开资料里的私下联系方式），不要在公开 issue 中贴敏感复现细节或凭据。
- 报告请附：ClamAwake 版本（`vd-engine version` 与 `ClamAwake status` 的 `gate_service`/`gate_desired`）、macOS 版本、机型、影响面、复现步骤、已尝试的缓解。**不要附带管理员密码、钥匙串内容或完整个人日志**。
- 已知不在本期范围、但仍欢迎报告新变体的问题：ad-hoc 授权无法密码学绑定载荷、in-app 安装/修复/卸载经管理员授权执行用户可写 App 内脚本的残余风险（§2）；同级用户进程可驱动 ClamAwake 本体/使闸关闭的边界（§3）；与 LidKeep/手工 pmset 并用导致的互相覆盖（§6）。
