# ClamAwake 架构说明

> 适用版本：0.3.11 工作树（2026-12-28）。代码/测试/设计单/调查/评审记录已本地提交 `4c09dfd`；文档已随本地提交落地（未 push）；未 push、未 tag、未发版。本文写本产品真实机制与边界，不照抄竞品；行为以源码为准：`shell/Sources/ClamAwake/`、`src/vd-engine.swift`、`scripts/`。验收见 [ACCEPTANCE.md](ACCEPTANCE.md)，分发见 [DISTRIBUTION.md](DISTRIBUTION.md)，安全边界见 [SECURITY.md](../SECURITY.md)。

## 1. 产品分工：三样东西各管一件事

- **虚拟屏（`vd-engine`）= 熄屏件**：给系统挂一块虚拟显示器并镜像内屏，合盖后由它承接显示，内屏熄灭但视觉采集仍有画面；它不负责防睡。
- **`caffeinate -d -s` = 断言**：进程级显示/系统断言，随进程生灭、零授权；实测挡不住合盖路径。
- **`pmset -a disablesleep 1` = 闸**：系统级禁睡策略，强、持久、跨重启，写入/撤除都要管理员授权；电池档合盖防睡靠它全覆盖。

菜单栏壳（`shell/`，AppKit `NSStatusItem` + `NSMenu`）是宿主与唯一控制面：同一套方法服务菜单、右键、CLI 与启动恢复。

## 2. 进程与状态模型

- `ClamAwake.app`：菜单栏壳，注册控制端口与登录项，持有保活状态机 `EngineController.Phase`（`stopped` / `starting` / `running(displayID)` / `failed`）。
- `vd-engine create 1800 1169 --hold --mirror-main`：壳拉起的引擎子进程（0.3.9 起非 HiDPI、像素 1800×1169）；屏的生命周期等于进程生命周期，停止只能结束进程（SIGTERM，3s 后 SIGKILL 兜底）。
- `caffeinate -d -s`：与引擎同时拉起、同时结束的子进程。
- 壳用 0.4s 轮询 CoreGraphics 在线列表差集确认新屏（`kya` vendor 优先），不看引擎 stdout（`--hold` 下管道全缓冲）。
- 壳不写系统级状态文件之外的数据；`UserDefaults`（bundle id `com.clamawake.app`）存档位、规则、恢复键与两拍预告标记。

## 3. 两档与授权模型

| 档位（`mode`） | 菜单文案 | 实际防睡件 | 授权 |
|---|---|---|---|
| `battery`（默认） | 任何情况都不睡 | 虚拟屏 + 断言 + pmset 闸（随保活生灭） | 开/关保活各一次管理员授权（闸已是目标值时免弹）；`quit` 撤闸也弹 |
| `plugged` | 只在充电时不睡 | 虚拟屏 + 断言（无闸） | 全程零授权；电池上合盖会睡，菜单给护栏警告与一键换电池档 |

- 无 root 助手、无守护进程；`osascript … with administrator privileges` 只用于执行 `pmset -a disablesleep 1/0`。
- 闸的补/撤由保活 phase 变化沿驱动：`starting|running → running` 进入 running 时补闸（建屏失败不弹；先核对 `engine.isProtecting`，历史 `.running` 沿迟于自动停止到达时不补闸、不开监控）；`starting|running → stopped|failed` 撤闸（用户主动关时先走原子序，沿上是幂等兜底）。app 启动时初始 `.stopped` 不触发沿，避免开机自动弹窗。
- **两拍授权预告**：CLI 的 `start`/`stop`/`toggle` 若会弹窗，首跑只返回 `needs_user_auth=yes` + `prompt_text=`、退出码 5，5 分钟内重跑同一命令（标记键 `authAnnouncedAt`/`authAnnouncedAction`，int 秒）才执行；闸已是目标值不进两拍。`mode` 切换与 `quit` 的弹窗**不进两拍**。预检会拒开的 `start` 不进两拍（不弹窗），且预检拒开分支会 `ControlAuth.consume()` 清掉旧预告标记——被拒后条件恢复的下一次 `start` 必须重新从预告（exit 5）开始，不会跳过转达直接弹窗。
- 授权飞行中（`sleepGuard.isApplying`）的 `status` 是飞行前快照；等落定后重读 `protecting`/`sleep_guard` 终态。

## 4. 开启、停止、补闸、撤闸与残留

### 4.1 开启（`startKeepAlive`，菜单/右键/CLI/启动恢复共用）

0. **幂等空操作**：保活已 `running`/`starting`（`keepAliveOn`）时直接返回——不跑预检、不清 `lastAutoStop`、不改 `last_auto_stop`、不发通知、不写日志。
1. 清空内存里的 `lastAutoStop` / `lastStopWasPreflight`；对当前读数做**开启前预检**（只看热压力与电量，倒计时不参与）。命中则拒开：不建屏、不弹授权，写 `last_auto_stop` 与 `lastStopWasPreflight=true`、`ControlAuth.consume()` 清两拍标记、日志 `start-blocked reason=<reason> <读数>`、best-effort 通知，返回；保留既有 `resumeKeepAliveOnLaunch`（不写也不清；若原来为 true，下次启动条件满足时仍会尝试恢复）。
2. `engine.start()`：spawn `caffeinate` + 引擎，phase `starting` → 轮询得新屏后 `running`。同时写 `resumeKeepAliveOnLaunch=true`。
3. 进入 `running` 沿：先核对 `engine.isProtecting`；电池档且闸不在 → 补闸（弹一次授权；被拒/写入失败 → `finishStop` 回滚整个开启，但授权飞行期间已切到 `plugged` 则不回滚）；随后启动自动停止监控（起倒计时、5s 轮询、立刻评估一次）。

### 4.2 手动停止（`stopKeepAlive`，原子）

- 电池档且闸在（或 `isApplying` 在途）→ 先撤闸；撤闸成立 → `finishStop`。
- **取消语义分两种状态**：① 保活在运行中手动 `stop`、撤销闸被取消/失败 → **关闭整体未发生**（保活继续 `protecting=yes`、`resume` 键不动）；② 自动停止后的电池档残留态（`protecting=no` 且 `sleep_guard=on`）再 `stop` → 只是撤闸，取消 = 闸仍在、保活仍是停的（`protecting=no`），不要报成「保活还在跑」。
- 闸不在（插电档或闸已撤）→ 直接 `finishStop`。
- `finishStop` = `engine.stop()` + 清 `resumeKeepAliveOnLaunch=false` + 刷图标。手动关闭/自动停止/补闸被拒回滚走这里；退出收尾不走这里，因此**不清 resume 键**。

### 4.3 自动停止（详见第 7 节）

`performAutoStop` 置 `skipNextReleaseOnInactive` 后调用 `finishStop`：只停引擎与断言，**不在无人值守时弹撤闸授权窗**。phase 变化沿看到该标记就跳过 `releaseGuardIfNeeded` 并清标记；电池档闸保留为残留，由菜单出口或下次手动关闭/退出收。

**已知极端窗口**：电池档补闸授权提示在途时触发自动停止，用户稍后允许 → 引擎已停、闸落为残留（`protecting=no` 且 `sleep_guard=on`），按「不自动撤闸」边界记录，由菜单出口/下次 stop 收。

### 4.4 退出（quit / SIGINT / SIGTERM）

- 菜单与 CLI `quit` 走 `NSApp.terminate` → `applicationShouldTerminate` 返回 `.terminateLater` → `prepareForTermination`：`beginTermination()`（沿上不再撤闸）、停引擎；若有在途写入先等它落定，若闸仍在则 `setEnabled(false, whenDone:)`；落定后回话退出。**用户取消撤闸也照退**，残留留给菜单出口。退出收尾**不清 `resumeKeepAliveOnLaunch`**（保留 true 供下次启动恢复）。
- CLI `quit` 的 terminate 必须排到 `RunLoop.main.perform`（不能排主队列：`.terminateLater` 的嵌套等待会饿死主队列上的 reply，0.3.10 修复）。
- SIGINT/SIGTERM：信号 handler 同样走 `beginTermination` + 停引擎 + `NSApp.terminate`，并由全局队列 10s 后 `exit(0)` 兜底；两信号同到只走一次。

### 4.5 残留态与出口

- `sleep_guard=on` 而保活已停（电池档自动停止、撤闸被取消、启动失败、**SIGKILL/崩溃/断电**等）：菜单在 `keepAliveMode == plugged || !keepAliveOn` 时显示「⚠ 系统级禁睡仍开着（合盖不睡但屏幕会亮着）」+「恢复系统睡眠默认」出口（点击后走既有授权弹窗）。
- 菜单出口是唯一不依赖本次进程收尾的清理途径；崩溃/断电自愈不在本期，归 `goal-18b9e3`（见 SECURITY.md）。

## 5. 启动恢复与登录项

- `resumeKeepAliveOnLaunch`：开启流程在 `engine.start()` 时置 true；只有 `finishStop()`（手动关闭成立/自动停止/补闸被拒回滚）清 false；**退出收尾（quit/SIGTERM）不清**（保留 true 供下次启动恢复）；预检拒开不写也不清（既有 true 保留，下次启动条件满足时再试）。app 启动时先于控制端口执行 `resumeKeepAliveIfNeeded` → 走同一条 `startKeepAlive`（同预检、同补闸、同监控），若 phase `.failed` 则每 2.5s 重试、最多 2 次（只重试引擎启动，不重试授权窗）。
- `install.sh` 换装另行记录换装前是否 `protecting=yes`：quit 前记下，装好后主动 `start --wait` 恢复（不依赖 app 的 resume 键）。
- 登录项：`SMAppService.mainApp`；菜单「开机自启」或 `login on|off` 注册/注销；`status` 的 `login=on|off` 来自运行时查询，待批准时菜单给系统设置入口。

## 6. 控制通道与状态读数

- 本机同用户 `CFMessagePort`（默认 `com.clamawake.app.control`；测试实例可用 `CLAMAWAKE_TEST_PORT` 覆盖），回调主线程，命令分派进 `StatusBarController.handle(controlCommand:)` 与菜单共用同一组方法；CLI 未连上端口时 `open -b com.clamawake.app` 拉起（`quit`/`readme` 除外）。
- 命令：`status`、`start [--wait]`、`stop`、`toggle`、`login on|off`、`mode plugged|battery`、`battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1-1440>`（`0` 等价 `off`）、`quit`、`readme`。`readme` 纯本地输出；`start --wait` 最多轮询 10s 直到不在 `starting`；保活已运行/启动中时 `start` 为幂等空操作。
- CLI 退出码：0 成功/读到状态；1 `phase=failed`；2 用法/参数越界；3 控制端口不可达；5 授权预告（需转达后重跑）。
- `status` 输出（`key=value`）：`phase`、`display_id`、失败时 `error`、`protecting`、`login`、`sleep_guard`、`mode`、`power`、`battery_stop`、`thermal_stop`、`countdown`、`countdown_remaining`、`last_auto_stop`。`sleep_guard` 每次读实时 `pmset -g`（测试假闸下为内存态），`power` 实时读 IOPS；`last_auto_stop` 是进程内存值（重启即清，跨重启证据看 `shell.log`），同时承载两种原因——真自动停止（`battery|thermal|countdown`）与预检拒开（`battery|thermal`）；菜单文案区分（「上次自动停止：…」/「上次未开启：…」），日志行区分（`auto-stop` / `start-blocked`）；运行中 `start` 空操作不改它。`countdown_remaining` 仅在运行中且有倒计时时非空。
- 事件日志：`~/Library/Logs/ClamAwake/shell.log`，ISO8601 时间戳 + 单行 `auto-stop reason=<reason> <key=value 读数>` 或 `start-blocked reason=<reason> <key=value 读数>`（如 `battery_percent=25 threshold=30`、`thermal=serious`、`countdown_minutes=30`）；**事件行不写字面 detail 字段**，`reason=<reason>` 后直接跟空格分隔的读数；每次预检拒开都写一行；不含持续状态。

## 7. 自动停止策略（`StopRules.swift`）

- **纯策略/副作用分离**：`StopPolicy.evaluate(rules:sample:)` 无 I/O 可单测；采样（IOPS 电量、`ProcessInfo.thermalState`、`systemUptime`）、定时器与停止动作在 `StatusBarController`。
- **判定顺序（先命中先返回）**：热压力 → 倒计时 → 电量。

| 规则 | 默认 | 范围/语义 |
|---|---|---|
| 电量阈值 | 开，20% | 仅用电池时且读到电量：`percent <= 阈值` 触发；阈值 5–95（CLI 校验；菜单预设 10/15/20/25/30/40/50% 加当前自定义值）；百分比向下取整（20.6%→20%）；只认内置电池；读不到电量不触发（此时阈值保护失效，`power` 也可能显示 `ac`）。`battery-stop <n>` 会同时把开关打开。 |
| 热压力 | 开 | `ProcessInfo.thermalState` 映射 nominal/fair/serious/critical；**serious 或 critical** 触发；未知枚举值按 serious（fail-safe）；不可配阈值。 |
| 倒计时 | 关（0） | 1–1440 分钟；保活进入 `running` 时起算；用单调时钟 `ProcessInfo.systemUptime` 秒；运行中改时长→按新时长从头计时；运行中改 0→取消；改电量/热规则不重置倒计时；停止/失败清截止时间。`countdown 0` 等价 `off`。 |

- **评估时机**：只在 `protecting=yes`（`running`）时评估；进入 running 立即一次 + 5s 轮询 + 电源变化回调 + 热状态变化通知 + 运行中改规则立即评估（`applyStopRules`）。`starting` 不触发。
- **开启前预检**：复用同一策略但 `deadline=nil`（只看热与电量）；电池档、用电池且 `percent <= 阈值`，或热压力 ≥ serious 时拒开（`phase=stopped`、`last_auto_stop=battery|thermal`、`start-blocked` 日志、`ControlAuth.consume()` 清两拍标记；不写也不清 `resumeKeepAliveOnLaunch`）。规则关闭时不拦；降回阈值以下/降温/接电后可再开（电池档两拍须重新预告）。已运行/启动中 `start` 不进入预检。
- **触发路径**：`performAutoStop` → 写 `last_auto_stop`、`lastStopWasPreflight=false`、日志 `auto-stop reason=… <读数>`、停监控、置 `skipNextReleaseOnInactive`、`finishStop`、best-effort 通知（`osascript display notification`，锁屏/勿扰/权限下可能不显示，不作唯一告知）。菜单顶部真自动停止显示「上次自动停止：…」，预检拒开显示「上次未开启：…」。
- **时钟与重启语义**：倒计时截止只存内存，基于 `systemUptime`（不受系统时间/NTP 跳变影响）；app 重启或 `resumeKeepAliveOnLaunch` 恢复时从进入 running 重新起算；规则持久化在 `UserDefaults`；`last_auto_stop` 仅进程内有效。跨系统睡眠的计时语义未实机验证。
- **电池档收尾边界（关键）**：自动停止只保证停引擎/虚拟屏/断言并置 `protecting=no`；电池档 `sleep_guard` 可能仍为 `on`，机器仍被系统级闸保持唤醒。菜单出口/下次手动 stop/quit 才收残留（残留态再 stop 只撤闸；取消则闸仍在、保活仍停）。插电档无闸，自动停止即完整停止、零授权。电池档补闸提示在途时触发自动停止的极端窗口见 §4.3。
- **不能声称**：低电量阈值在电池档**不构成防过放保护**；热压力停止只卸载虚拟屏负载、不保证散热；无人值守自动撤闸未实现（归 `goal-18b9e3` 与 ⑤ 路线）。

## 8. 智能体三面

`skills/clamawake/SKILL.md`（技能装载面）、README/README.en 的「For AI agents」节（自取面）、`ClamAwake readme` 输出的 `AgentReadme.swift`（运行时面）三面同向：命令与 status 字段、授权两拍、预检拒开、电池档残留与收尾判据、承诺分级。当前靠人工同步（teach test 未自动化），改动任一面须核对另两面。

## 9. 与 LidKeep 的差异

- LidKeep 的「自动停止=自动恢复系统睡眠」依赖 root Recovery 守护进程、看门狗与持久恢复记录；ClamAwake 无 root 助手、无后台服务，pmset 写入/撤除只能走管理员弹窗，因此自动停止只做策略层，电池档撤闸交回在场用户。
- ClamAwake 不引入第三方依赖（无 Sparkle、无公证链、无自动更新）；崩溃/断电/残留自愈由独立卡 `goal-18b9e3` 处理，公证与自动更新属候选⑤（本期不吸收，理由见 [DISTRIBUTION.md](DISTRIBUTION.md)）。
