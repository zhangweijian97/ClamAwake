# 验收说明

> 适用版本：0.3.11 工作树（2026-12-28）。代码/测试/设计单/调查/评审记录已本地提交 `4c09dfd`；文档已随本地提交落地（未 push）；未 push、未 tag、未发版、未换装 `/Applications`（仍 0.3.10）。**本轮完成了技术/功能验证（含评审修复后复核），未做过夜级实机验证，也未做真机低电/热压力验证**。本文把「可重复检查」与「仍待实机确认」分开写。

## 1. 静态与构建验收

```sh
cd <仓库根>
# 版本四值（当前都应为 0.3.11 / 11）：
grep -m1 'let engineVersion' src/vd-engine.swift                        # 0.3.11
grep -nE 'APP_VERSION=|CFBundleVersion|string>11<' scripts/build-app.sh
grep -n 'ClamAwake v' shell/Sources/ClamAwake/ClamAwakeApp.swift       # ClamAwake v0.3.11

# 构建（版本闸核对 APP_VERSION 与 engineVersion；不一致直接中止）：
scripts/build-app.sh                 # → dist/ClamAwake.app
# DMG 验收另跑 scripts/make-dmg.sh（当前 dist/ClamAwake.dmg 是 11-23 旧产物，不能当 0.3.11 用）

# 最终产物读数（2026-12-28 复核，最终 AgentReadme 重建后）：
dist/ClamAwake.app/Contents/Resources/vd-engine version          # version=0.3.11 / arch=arm64
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/ClamAwake.app/Contents/Info.plist   # 0.3.11
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' dist/ClamAwake.app/Contents/Info.plist             # 11
dist/ClamAwake.app/Contents/MacOS/ClamAwake readme | grep -c 自动停止   # 5（纯本地输出，不拉起 app）
codesign -dv dist/ClamAwake.app 2>&1 | grep -E 'Signature|flags|TeamIdentifier'   # adhoc，无 Team

# 冒烟（不要无参数运行构建出的 app，会起 GUI 挂住冒烟）：
dist/ClamAwake.app/Contents/MacOS/ClamAwake __usage_probe__; echo $?  # usage + 退出码 2
```

- 环境自检（只读）：`vd-engine doctor` 五项检查（`private_class` / `caffeinate` / `displays` / `keepalive_running` / `lid_sleep`）；`lid_sleep` warn 需人工处理，不在自动验收里代跑 `sudo pmset`。
- 引擎宿主回归 `--selftest`（会真实建一块虚拟屏再停掉，无 GUI、不碰 pmset 闸）：**本轮未跑**——执行验收时生产 `ClamAwake` 正在保活（有虚拟屏在跑，避免双虚拟屏干扰）；待生产空闲后补测并记录读数。不要写成已跑。
- **当前实测**：最终 `dist/ClamAwake.app` 已用最终 `AgentReadme.swift` 重建（20:57），版本三读数与 `readme` 计数如上；`/Applications/ClamAwake.app` 仍为 0.3.10（未换装）；`dist/ClamAwake.dmg` 为 11-23 旧产物。

## 2. 单测与集成测试

```sh
# 单测（纯策略/采样/菜单构造，不碰系统）
swift test --package-path shell

# 集成（先 scripts/build-app.sh；会真实起停测试副本 app 与引擎）
bash shell/Tests/Integration/auto-stop-e2e.sh
```

**本期实测结果（2026-12-28 20:26–20:35 评审修复后复核，见 `设计/2026-12-28-LidKeep优点吸收实施单.md` §5.1）**：

- `swift test --package-path shell`：**15 例全过**。`StopRulesTests` 12 例（原有 10 项：电量阈值边界/仅电池/关闭与自定义、热压力四档与关闭、倒计时边界与缺席、判定优先级、5–95/1–1440 校验与夹取、默认值、往返持久化；新增 2 例：电量百分比向下取整与非法值、`CLAMAWAKE_TEST_ON_BATTERY` 布尔解析）；`AutoStopMenuTests` 3 例（真实 `NSMenu` 结构、勾选态、action 改写配置）。
- `bash shell/Tests/Integration/auto-stop-e2e.sh`：**98 项检查全过**。覆盖：默认值与 status 新字段、CLI 越界拒绝（exit 2）、运行中倒计时改值重计与取消、倒计时到点自动停止、自动停止后可再开启且清 `last_auto_stop`、电池阈值运行中触发、热压力预检拒开与运行中触发、规则关闭后不误停、配置重启持久化、**电池档假闸下自动停止不自动撤闸（`sleep_guard` 仍 on）且手动 `stop` 两拍后撤闸**、**预检拒开清理两拍预告标记及条件恢复后重新 exit 5 预告**、**`resumeKeepAliveOnLaunch` 恢复被预检拦下（保留 resume=1）与条件满足后恢复、倒计时从 running 重起算**、**运行中 `start` 幂等且不写 `last_auto_stop`**、引擎进程退出、`shell.log` 事件行、测试前后系统 `SleepDisabled` 未变、生产 app pid 不变/未被拉起。
- 集成测试隔离：把 `dist/ClamAwake.app` 拷到临时目录，改 bundle id 为 `com.clamawake.app.e2e`，控制端口用 `CLAMAWAKE_TEST_PORT`（独立端口）、假闸用 `CLAMAWAKE_TEST_SLEEP_GUARD`（只改内存态，不读写真实 pmset、不弹 osascript）、读数用环境变量注入、日志写临时目录（`CLAMAWAKE_TEST_LOG_DIR`）。**测试可与正在运行的生产 app 并存**，不会给生产端口发命令（测试前后核对生产 pid 不变或未被拉起）。
- 前置条件：系统 `SleepDisabled=0`（否则脚本以退出码 9 中止）；不再要求生产 `ClamAwake` 停止。
- **口径**：上述两项是技术/功能验证（含注入读数与假闸），**不是过夜验证，不是真实低电/真实热压力验证，也不覆盖真实 pmset 授权弹窗路径**。

## 3. CLI 契约验收点

- 退出码：0 成功/读到状态；1 `phase=failed`；2 用法错（未知命令、参数缺失、`battery-stop` 非 `on|off|5–95`、`thermal-stop` 非 `on|off`、`countdown` 非 `off|0|1–1440`）；3 控制端口不可达；5 授权预告（非成功非失败，转达后 5 分钟内重跑）。
- 两拍授权：电池档下会弹窗的 `start`/`stop`/`toggle` 首跑只输出 `needs_user_auth=yes` + `prompt_text=`（退出码 5，不执行）；同命令 5 分钟内重跑才执行。闸已是目标值不进两拍；`mode`/`quit` 不入两拍。
- **预检拒开与两拍**：预检会拒开的 `start` 不出预告；被拒时会清掉旧的两拍预告标记（`ControlAuth.consume()`），条件恢复后的下一次 `start` 必须重新从 `exit 5` 预告开始，不会跳过转达直接弹窗。
- **运行中/启动中 `start` 空操作**：不跑预检、不清 `last_auto_stop`、不发通知、不写日志、不改 phase。
- **预检拒开的恢复语义**：不写也不清 `resumeKeepAliveOnLaunch`；若它此前为 true（启动恢复路径），保留 true，下次启动条件满足时会再尝试恢复（Phase 7 断言）。
- 飞行中快照：第二拍返回时弹窗尚未落定，此刻 `status` 可能是飞行前旧值；输入密码后重跑 `status` 读 `protecting`/`sleep_guard` 终态。
- 自动停止相关命令：`battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1-1440>`（`0` 等价 `off`）不弹窗、不进两拍；执行后直接返回新 `status`。`battery-stop <n>` 会同时打开电池规则。
- 手动 `stop` 取消语义：保活运行中取消 = 关闭未发生、保活仍在跑（`protecting=yes`）；自动停止后的电池档残留态（`protecting=no` + `sleep_guard=on`）取消 = 闸仍在、保活仍是停的。
- **菜单核对**：已改为代码层 `NSMenu` 单测（AutoStopMenuTests 3 例：真实菜单对象结构/勾选态/action 改写配置）；**CUA 真点菜单未做**（该独立测试实例的授权请求超时，不重试）——不写已点验。

## 4. 自动停止四格验收

| 格 | 场景 | 状态 | 通过读数 / 待做说明 |
|---|---|---|---|
| ① 插电档倒计时**过夜** | `mode plugged` + `countdown 30` + `start --wait` + 合盖过夜 | **待做（未验证）** | 次晨：`status` 为 `protecting=no`、`last_auto_stop=countdown`（若 app 未重启）、`countdown_remaining=` 空、`sleep_guard=off`；`shell.log` 有 `auto-stop reason=countdown countdown_minutes=30`，时间戳≈起点 + 30 分钟；`vd-engine list` 无 `kya=yes` 屏；无 vd-engine / caffeinate 进程。本轮只做了注入读数下的 1 分钟倒计时（含运行中改值重计/取消）到点自动停止。 |
| ② 电池档真实低电**过夜** | `mode battery` + 默认 20% + 真实电池用到阈值 + 合盖过夜 | **待做（未验证）** | 次晨：`shell.log` 有 `auto-stop reason=battery battery_percent=<p> threshold=20`；`protecting=no`、`sleep_guard=on`（残留，设计不自动弹撤闸窗）；用户在场点菜单「恢复系统睡眠默认」并输密码后 `sleep_guard=off`、`pmset -g` 的 `SleepDisabled=0`。本轮只用注入电量 + 假闸验证了运行中触发与不自动撤闸机制。 |
| ③ 热压力 | 真实设备热压力达到 serious/critical | **待做（未验证）** | 本轮用 `CLAMAWAKE_TEST_THERMAL=serious` 验证了预检拒开与运行中触发（`last_auto_stop=thermal`、`shell.log` 有 `auto-stop reason=thermal thermal=serious`）；真实机体热压力场景未复现。 |
| ④ 预检拒开 | 电池档/`plugged` 档 + 已越线读数时 `start` | **机制已验证（注入）**；实机待验 | e2e 已验：`protecting=no`、`phase=stopped`、`last_auto_stop=battery/thermal`、`shell.log` 有 `start-blocked reason=…` 行、无引擎进程、不弹授权；电池档被拒会清两拍预告标记，条件恢复后重新 `exit 5` 预告；关闭对应规则/接电/降温后可正常开启；启动恢复路径同受预检并保留 resume=1。 |

补充：自动停止后的 `last_auto_stop` 是进程内存值，app 重启即空；跨重启的验收依据看 `shell.log`。通知是 best-effort，不作为通过判据。电池档假闸测试证明的是「自动停止路径不调用撤闸/不弹窗」的机制，**不代表真机 pmset 授权窗与用户取消路径已实机验证**。已知极端窗口（电池档补闸提示在途时触发自动停止、用户稍后允许）会留下 `protecting=no` + `sleep_guard=on` 的残留，按不自动撤闸边界记录。

## 5. 读数位（按场景取用）

| 读数 | 命令 / 位置 | 说明 |
|---|---|---|
| 应用状态 | `ClamAwake status` | 字段见 ARCHITECTURE §6；`status` 会把未运行的 app 拉起 |
| 自动停止/拒开事件 | `~/Library/Logs/ClamAwake/shell.log` | `auto-stop reason=<reason> <key=value 读数>` / `start-blocked reason=<reason> <读数>`（无 `detail` 字段；如 `auto-stop reason=battery battery_percent=25 threshold=30`），ISO8601 前缀；只追加不轮转；每次拒开都写一行 |
| 虚拟屏 | `vd-engine list` | 保活中应有 1 行 `kya=yes`；停止/自动停止后应无 `kya=yes` |
| 系统闸 | `pmset -g \| grep -i SleepDisabled` | `1`=闸在，`0`=默认；也看 `status` 的 `sleep_guard` |
| 进程 | `pgrep -x vd-engine`、`pgrep -x caffeinate`、`pgrep -x ClamAwake` | 自动停止后前两者应消失；测试时核对生产 app pid 不变 |
| 菜单表面 | 左键菜单（人工） | 顶部：真自动停止「上次自动停止：…」、预检拒开「上次未开启：…」、运行中倒计时剩余；残留闸警告 +「恢复系统睡眠默认」；「自动停止」子菜单勾选态（结构/勾选/action 已有 NSMenu 单测；真点菜单未做） |
| 屏幕分辨率守护 | `~/Library/Logs/ClamAwake/vd-engine.log` | 与自动停止无关；排障显示拓扑问题时看 |

## 6. 不能声称的项

- **不是已发版**：截至 2026-12-28，代码/测试/设计单/调查/评审记录已本地提交 `4c09dfd`，文档已随本地提交落地（未 push）；未 push、未 tag、未发 Release、未换装 `/Applications`（仍 0.3.10）。当前 latest 为 v0.3.10，且该 Release 资产只有 `ClamAwake-0.3.10.zip`（无 `install.sh`/`ClamAwake.dmg`），发 0.3.11 时须补齐资产（见 DISTRIBUTION.md）。
- **不是过夜验证**：三格过夜场景均待做；单测/e2e 只证明策略、进程、假闸与注入读数的路径。
- **真实低电/真实热压力未实机测试**：注入读数只证明机制；不称「电池耗尽前必停」「过热必停」。
- **真实 pmset 授权窗路径未由自动化覆盖**：电池档自动停止不自动撤闸由假闸测试证明调用路径；真实弹窗、用户取消/允许、真机残留恢复需人工/实机验收。
- **电池档自动停止不自动撤闸，不构成防过放保护**：它只保证停引擎/虚拟屏/断言（`protecting=no`）；`sleep_guard=on` 残留时机器仍不睡，需用户点菜单出口并授权。热压力停止只卸载虚拟屏负载。
- **ad-hoc 签名无 Gatekeeper 保证**：未公证，首次打开需右键；不称「可免右键安装」。
- **未验证跨系统睡眠的倒计时语义**；倒计时不跨 app 重启保留。
- **不称通知必达**：`osascript display notification` 在锁屏/勿扰/权限受限下可能不显示。
- **README 的 L3 结论（合盖后机器没睡）仍只能由人合盖确认**；`protecting=yes` 只到 L2。
- **菜单真点（CUA）未做**；**`--selftest` 本轮未跑**（生产在保活，避免双虚拟屏干扰）。

## 7. 本轮未覆盖 / 后续验收

- 三格过夜实机（见 §4）；合盖/开盖、锁屏/勿扰下通知与菜单可见性；系统时间/NTP 跳变与系统睡眠对倒计时的实测影响。
- CUA 真点菜单（本轮授权请求超时未做，不重试）；`--selftest`（待生产空闲后补测并记录）；真实 pmset 授权弹窗下撤残留闸与取消路径。
- 崩溃/断电/`SIGKILL` 后的残留闸自愈归 `goal-18b9e3`，不在本轮验收范围。
