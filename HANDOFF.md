# ClamAwake 项目 HANDOFF

> 本文件是项目级长期上下文：定位、结构、构建发布链、关键决策与坑。**进度与当前推进以 goal board 为准**（方向卡 `goal-85105e`，产品化探讨 `goal-645c4e`，项目卡 `proj-b407e1`），这里不复制进度。

## 2026-12-29 17:05 0.4.1 双修复代码收口（最新，先读）

- **已完成（分支 fix/colorsync-stable-serial，未 push/未换装/未发版）**：goal-0c75e0 密码链 + goal-9aba91 虚拟屏身份稳定化，版本 0.4.1（bundle 13）。commit：17d7d28（密码链：resume 遇 service unavailable 判暂态 → deferServiceUnavailable，1.5s×12 重试、每次重新 evaluateResume，预算耗尽 fail-closed 不弹密码窗；daemon 空闲退出 5s→30s；重试守卫改「不在 running 即重试」）；0c6a3e6（身份：DisplayIdentity.swift 为三元组唯一事实源，serial 从 productID 派生（非 0、同尺寸恒定），vd-engine 弃用 UInt32.random；build-app.sh 引擎编译改为临时目录 main.swift+DisplayIdentity.swift 组装）。
- **验证读数**：swift test 全绿（ClamAwakeTests 110 + GateTests 97 = 207，0 失败；新增冷启动 defer→就绪自动 hold 无密码窗、预算耗尽 fail-closed、DisplayIdentity 4 例）；身份实验：编译引擎连续建屏 3 次（1800x1169），/Library/ColorSync/Profiles/Displays/ 文件数 244→244、目录 md5 前后一致（11004457921826b65f6e55fda5da2507）——ICC 不再随建屏新增。
- **注意**：e2e auto-stop 场景 pin 指向不存在路径（notInstalled → 回退路径），unavailable 暂态由单测覆盖；单测/开发期不会触发真实管理员密码窗（假闸 CLAMAWAKE_TEST_SLEEP_GUARD 生产 bundle id 下忽略）。存量 228 个泄漏 ICC 未动（HANDOFF 16:25 段的步骤 (3) 清理仍待一次管理员授权）。
- **复审修复（同日，评审 needs-fixes）**：C-1 gate-service.sh bundle 版本 12→13 + build-app.sh 加 app/daemon 版本一致性自检（不等即构建失败）；I-1 defer 预算与引擎重试预算解耦（scheduleResumeRetry consumesRetryBudget:false，1.5s×12 真实可达）；I-2 新增走真实调度环的预算归属用例；M-1 swiftc 失败时 ENGINE_TMP trap 清理；M-3 本条与 README 升级注记补「升版必须重装掌闸服务，否则 pin client_version 旧版 → probe mismatch → 密码窗（设计内回退，非修复失效）」；M-2 serial=productID 低 16 位的尺寸碰撞已注释记录（当前尺寸档用不到）。

## 2026-12-29 16:25 换场现场

- **已完成**：0.4.0 于 15:21 本地换装（一次管理员授权）；免密开关（AI 通道两拍 + 确认窗允许）与崩溃自动撤闸/自动恢复已实测通过；独立复评通过；代码 f8589cb + 文档 d6b9a6e（未 push/未 tag/未发 Release）。
- **16:12 第二次重启后的两件新事**：① 登录自动恢复遇掌闸服务冷启动（登录时 probe 连续 unavailable → 退回 osascript 管理员密码窗并被取消 → 保活未开；shell.log `gate-write path=osascript action=hold source=resume result=cancelled`）→ 已另立 **goal-0c75e0**；② 之后手动用免密确认窗 start（display 5）成功，但 ClamAwake 既有的「虚拟屏 × macOS ColorSync」泄漏再次触发（ColorSync 进程合计约 20% CPU，停掉 vd-engine 也不停）。
- **根因已定位（源码）**：`src/vd-engine.swift:228` 每次建虚拟屏用 `UInt32.random(in: 1...0xFFFF)` 作 serialNum → 每次都是新显示身份 → `/Library/ColorSync/Profiles/Displays/` 每次新增一个 `ClamAwake 画布-<UUID>.icc`；自 11-08 累计 228 个（总 243 个 ICC；0.3.11 同源）。**重启只清内存里的 ColorSync/WindowServer 循环，不清这些文件；再开虚拟屏会再触发**。已另立 **goal-9aba91**。
- **当前现场（16:25）**：ClamAwake 已停 —— `phase=stopped`、`protecting=no`、`SleepDisabled=0`、state `desired=false`、本地 resume 键已删（下次登录不会弹密码窗、不会自动开保活）；app/daemon 仍在（菜单栏可用）；ColorSync 仍约 15–20% CPU，待修复后的最后重启清理。**本文件 15:21–15:26 段中「当前 protecting=yes/display 7」已被本现场取代。**
- **下一场（新会话，用户 16:25「换场继续」已认可方向）**：主卡 **goal-9aba91**——(1) 小实验验证稳定 serial 能否让虚拟屏复用同一 ColorSync profile（不再新增 ICC）；(2) 改 `src/vd-engine.swift:228` 为稳定值；(3) 备份并移走 228 个旧 ICC + 重置 ColorSync 设备缓存（一次管理员授权）；(4) 同批修 **goal-0c75e0**（resume 在 service unavailable 时 defer+重试，不退回密码窗）；(5) 重建 0.4.1 → 测试/独立复评 → 一次管理员授权重装 → **最后只重启一次**验证 ColorSync 平稳 + 登录自动恢复。**goal-704aa7**（崩溃/被杀后孤儿 vd-engine/caffeinate 清理）用户未排序，可后置。
- 相关卡：goal-c728ed（B，完成，含换场补记）、goal-18b9e3（崩溃撤闸，完成；被 claude-code 会话锁，未回写）、goal-9aba91、goal-0c75e0、goal-704aa7。

## 项目定位

自研独立产品：单机 Mac 的 AI 熄屏保活工具——合盖后机器继续跑、屏幕熄灭。**独立发布链**（GitHub Releases + DMG、GPL-3.0 开源），不进个人成长系统的工具库、不进 tools-registry 部署链（制品管理系统口径：自研独立项目，部署属性只是维度）。

同一产品的另一仓：`项目库/研发项目/dsh-clamawake`（DSH 插件，随包分发同一引擎，发布到 npm）。

## 仓库结构

- `src/vd-engine.swift` — 虚拟屏引擎（建屏 / 护档 / 镜像 / doctor / version）
- `src/mirror-probe.swift` — 镜像工具
- `shell/` — SwiftPM 菜单栏壳（保活开关、登录项、睡眠授权）
- `scripts/build-app.sh` — 一条命令产 `dist/ClamAwake.app`（壳 + 引擎 + Info.plist + ad-hoc 签名）
- `scripts/make-dmg.sh` — 产 `dist/ClamAwake.dmg`（内部先跑 build-app.sh）
- `scripts/install.sh` — 单命令安装/换装（两拍授权、恢复保活、落定等待）
- `shell/Tests/` — 单测（`ClamAwakeTests/`：`StopRulesTests`、`AutoStopMenuTests`、`GatePolicyTests`、`GateStateTests`、`GateEnvironmentTests` 与支持文件；`ClamAwakeGateTests/`：协议/requirement/租约/存储/daemon/日志 97 例）与集成测试（`Integration/gate-install-test.sh`、`gate-service-e2e.sh`、`auto-stop-e2e.sh`、`GateTestSupport/{fake-engine.sh,GateTestSupport.sh,gate-xpc-probe.swift}`、`probe.swift`）
- `docs/` — 架构（ARCHITECTURE）、验收（ACCEPTANCE）、分发（DISTRIBUTION）、维护（MAINTENANCE）；`SECURITY.md` — 安全边界与漏洞报告；`skills/clamawake/SKILL.md` — 智能体技能形态
- `设计/`、`调查/`、`评审记录/` — 实施单/设计单、调研与独立评审（历史过程材料）

`dist/`、`构建/`、根目录的 `vd-engine`/`mirror-probe` 均已 gitignore，不入库。

## 构建

```sh
swiftc -O src/vd-engine.swift -o vd-engine
swiftc -O src/mirror-probe.swift -o mirror-probe
scripts/build-app.sh      # → dist/ClamAwake.app
scripts/make-dmg.sh       # → dist/ClamAwake.dmg
```

两条命令都无输出（或构建脚本最后打印完成）= 成功。

## 发布（对外承诺）

> 完整构建链、`install.sh` 行为、版本闸、发布状态与候选⑤边界见 [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md)；验收见 [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md)。本节保留动作序摘要。

**版本号三处同步**：`src/vd-engine.swift` 的 `engineVersion`、`scripts/build-app.sh` 的 `APP_VERSION` 与 `CFBundleVersion`、`shell/Sources/ClamAwake/ClamAwakeApp.swift` 的菜单文字。

动作序：

1. bump 三处 → commit
2. `scripts/make-dmg.sh`（**bump 之后再构建**，产物不早于源码）
3. 冒烟：`dist/ClamAwake.app/Contents/Resources/vd-engine version`、Info.plist 版本、DMG 内 app 版本
4. `git push` → `git tag -a vX.Y.Z` → push tag
5. `gh release create vX.Y.Z dist/ClamAwake.dmg --title "vX.Y.Z" --notes-file <notes>`（稳定版不勾 pre-release）
6. 安装位换装：替换 `/Applications/ClamAwake.app` → 重启应用（`resumeKeepAliveOnLaunch=1` 自动恢复保活）→ 读 `vd-engine version` 与日志核对
7. 存量版缺陷按发版惯例在旧 Release 页补 Known Issues（现象 / 影响面 / 缓解 / 修复版指向）

## 版本对齐

- 应用与引擎版本一致（0.3.x）。
- DSH 插件包内引擎必须跟随同一版本；插件自身版本（0.1.x）独立递增，见 `dsh-clamawake/HANDOFF.md`。
- `vd-engine version` 是跨通道对账的机器读数：应用与插件都靠它发现「引擎不同步」。

## 关键坑（都踩过）

- **建屏前的模式读数会污染进程缓存**：建屏前任何一次 `CGDisplayCopyDisplayMode` 调用都会初始化本进程的显示模式缓存，随后新建的虚拟屏在该进程里恒读 NULL、`CGDisplayCopyAllDisplayModes` 也拿不到——护档因此失明（v0.3.1 起，v0.3.3 修）。建屏前读数必须走 `screenMode`（NSScreen）。
- **镜像组 slave 的档位不能直接设**：直接 `CGDisplaySetDisplayMode` 返回 `CGError 1001`；要改走整配置（displayplacer 那种），代价是短暂拆镜像，引擎约 0.3s 内自动重挂。
- **两块虚拟屏并存时档位会被重排改写**：另一块虚拟屏的生灭会让 WindowServer 重排显示配置，本屏档位可能变成 800×520 / 800×600；镜像态不自愈（镜像成员改不了），离开镜像态（合盖、本屏升主屏）时护档按目标档恢复。见 README 故障排查。
- **ad-hoc 免签分发**：安装三步必须含「右键 ClamAwake → 打开」，否则用户装不上。

## 当前上下文（2026-11-12）

v0.3.3 已发布（GitHub Release + DMG，tag `v0.3.3`），修复 v0.3.1 起的护档失明回归；本机 `/Applications` 已装 0.3.3（引擎 pid 786），两轮真实合盖验证「模式正常 1800x1169」。v0.3.1 / v0.3.2 的 Release 页已标注 Known Issues。

## 2026-11-18 菜单栏右键切换保活 + 命令行通道（已发版 0.3.4）

用户需求：左键单击保持开菜单，右键单击作隐藏快捷键直接切换保活。实施单：`设计/2026-11-18-菜单栏右键切换保活.md`。

- **架构变化**：菜单栏壳从 SwiftUI `MenuBarExtra` 改为 AppKit `NSStatusItem` + `NSMenu`——MenuBarExtra 把左右键都接到开菜单，挂不了右键行为。菜单内容逐项复刻（状态段/保活开关/开机自启/登录项待批准/系统级防睡/退出/版本号），每次打开现算快照（pmset 读数与登录项状态实时刷新）。
- **行为**：右键＝切换保活；启动中再按＝取消这次启动。与菜单按钮共用 `setKeepAlive`，同样写 `resumeKeepAliveOnLaunch`。图标沿用 bolt.circle.fill / zzz，切换即变。
- **发版**：0.3.4（GitHub Release v0.3.4，含 DMG；应用/引擎/CFBundleVersion 三处同步 bump：0.3.4 / 0.3.4 / 5）。`dsh-clamawake` 插件内引擎仍是 0.3.3，下次插件发版时按 `scripts/build-engine.sh` 重建同步即可（插件只核对自身包内指纹，不影响运行）。
- **实机验证（2026-11-18）**：左键菜单正常弹出且内容完整；右键开 → `vd-engine list` 出 `kya=yes mirror_of=1`（id=99）+ caffeinate/vd-engine 进程齐 + 图标变实心闪电；再右键关 → 虚拟屏消失、进程退出、`resumeKeepAliveOnLaunch=0`。


## 2026-11-18 命令行控制通道（已发版 0.3.4）

用户要求：功能要能命令行调用，不必点菜单栏图标（代理测试不抢鼠标）。设计与实测见 `设计/2026-11-18-菜单栏右键切换保活.md` 的「追加：命令行控制通道」。

- **实现**：`shell/Sources/ClamAwake/Control.swift`——app 内 `ControlPortServer`（CFMessagePort `com.clamawake.app.control`，回调主线程）＋ CLI 侧 `ControlCLI`；命令分派进 `StatusBarController.handle(controlCommand:)`，与菜单/右键共用同一组方法，状态机单份。
- **用法**：`/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status|start [--wait]|stop|toggle|login on|off|sleepguard on|off|quit`；app 未运行时 CLI 自动 `open -a` 拉起（实测 0.43s 就绪）。输出为 `key=value` 行，`phase=failed` 退出码 1。
- **无参数**仍是 GUI 菜单栏分支；`--selftest` 不变。
- **卡顿读数**：命令行开保活 ≈ 0.25s（两段）、关 ≈ 0.06s；建/收显示器是 WindowServer 显示拓扑变更，换单模式/非 HiDPI 同量级，属机制固有成本（README 的中英「应用自带命令行」段已补，发版说明同步）。

## 2026-11-21 launchd 常驻方案判读：已被 app 形态取代（plist 移出运行位）

由来：`launchd-health-check` 自 2026-11-09 起每日报「未注册 2 项」，其中一件是本项目的
`com.clamawake.vd-engine`。当次核实的四条读数：

1. `/Applications/ClamAwake.app` 是登录项且 enabled（System Events 读 `path=/Applications/ClamAwake.app`）；
2. 在跑引擎来自 app 包内 —— `ps` 显示 `/Applications/ClamAwake.app/Contents/Resources/vd-engine create 1800 1169 --hidpi --hold --mirror-main`，`vd-engine version` = **0.3.4**；
3. `~/Library/LaunchAgents/com.clamawake.vd-engine.plist` 指向项目 `构建/vd-engine`（2026-11-08 19:11 构建），该二进制**不支持 `version` 子命令**（实测「未知子命令」）——比包内引擎旧；而 `vd-engine version` 正是应用/插件跨通道对账的机器读数；
4. plist 指定的 `/tmp/vd-prod.out`、`/tmp/vd-prod.err` 不存在 → 该 label 从未实际跑起来。

判读：这是 2026-11-08 那份实施单（`设计/f8e4a9-launchd常驻实施单-20261108.md`）的旧方案遗留，
产品后来走的形态是「app 自带登录项 + `resumeKeepAliveOnLaunch` + 命令行控制通道」（0.3.4），
launchd 那一支没落地也无需落地——同一条用户价值（重启后 AI 画布自动回来）已由登录项 + app 内建恢复承接。

处置：把运行位 plist 移入 `~/个人成长系统/_最近删除/launchd-未注册-plist-20261121/`（同目录 README 记判读与回滚）；
项目内正本副本 `deploy/com.clamawake.vd-engine.plist` 原样保留。实施单顶部已加状态注记，避免后来者照单执行拉起第二个旧引擎。
回滚（若将来要回到纯 launchd 形态）：先关 app 侧保活（避免两个引擎争同一虚拟屏），再把缓冲里的 plist 拷回
`~/Library/LaunchAgents/` 并 `launchctl bootstrap gui/$(id -u) <plist>`；同时把 plist 的 ProgramArguments 指向**当前版本**的引擎。

## 2026-11-21 v0.3.5：保活与系统级防睡合并为单开关（已装机验证）

用户需求：两个功能合并到一个开关——只防睡不镜像会出现「合盖屏幕还亮着」，不可接受。实施单：`设计/2026-11-21-保活与系统防睡合并单开关.md`（goal-141d32）。

- **语义**：开保活 = engine.start()（虚拟屏镜像+caffeinate）+ pmset 禁睡（已是 1 免弹窗）；关保活 = engine.stop() + 防睡自动回收（phase 观察统一触发，覆盖主动关/引擎意外死/启动失败三路，变化沿 starting|running→stopped|failed）。
- **防睡单独入口全删**（菜单项、CLI `sleepguard on|off`）；矛盾态（防睡仍开+保活已停）菜单警告行 +「恢复系统睡眠默认」项（唯一剩余的单独关出口）。`SleepGuard.setEnabled` 加 no-op 与 pendingTarget 接续（堵 osascript 飞行中回收被 isApplying 吞的窗口）。
- **实弹验证（2026-11-21）**：stop → 拆屏即时、授权后 SleepDisabled=0；start --wait → 建屏 display_id=123、授权后 SleepDisabled=1、引擎读数 mirror_of=1。装机位 /Applications 已是 0.3.5。
- 未发版（GitHub Release/DMG 待发）：bump/构建/冒烟/实机验证已过，发版动作见「发布」节动作序第 4 步起。

## 2026-11-21 v0.3.6：双模式——普通（零密码）/强力（pmset 拉闸）（已装机验证）

用户定调：0.3.5 合并单开关后每次开关都弹管理员密码，产品摩擦不可接受——「要从产品的角度考虑」。重构为模式档位（实施单：`设计/2026-11-21-双模式普通与强力.md`，goal-913ef4）：

- **普通模式（默认）**：虚拟屏镜像 + `caffeinate -d -s`（显示+系统断言，0.3.6 起加固）。零密码、随开关生灭、结构上无残留。
- **强力模式**：普通 + pmset disablesleep（电池合盖等「断言挡不住」场景兜底）。开保活弹一次授权、关保活再弹一次（已是目标值免弹）；SIGKILL 残留由矛盾态警告行+恢复出口兜底（0.3.5 机制保留）。
- 模式=UserDefaults `keepAliveMode`，菜单项切换（菜单/CLI `mode normal|power` 同路径）；切换时 pmset 对齐新模式（切强力+保活开→补闸；切普通→撤闸）。
- 实弹验证：普通模式开关各约 0.6s 零弹窗（pmset 全程不动）；强力模式开 8s 拉闸/关 4s 回闸（SleepDisabled 1→0 系统读数确认）；切回普通零弹窗。装机位已是 0.3.6。
- **机制对比沉淀（用户问答确立）**：pmset=拉闸（策略层全局禁令，覆盖合盖硬件事件路径，故强、持久、要 root）；断言=投票（请求层声明，随进程生灭，故弱、零成本、零残留）。强度=持久性=管理成本，三者同源。
- 未发版：0.3.5 与 0.3.6 均待 GitHub Release（用户点头即发）。

## 机制认知底座（2026-11-21 深夜定稿：合盖场景矩阵与四层分析框架）

当晚实测+考古+用户一手记忆确立的机制图景，是此后排障/文档/issue 响应的共同底座。

**分工模型**：防睡件管「机器跑不跑」，虚拟屏管「屏幕灭不灭」——虚拟屏在产品里的真实角色是**熄屏件**（承接显示让内屏熄灭），不是防睡件。用户原始痛点「合盖屏幕还亮着」= 有防睡、无熄屏件的形态。

**合盖结果矩阵**（无物理外接屏前提；「断言」指 caffeinate 三类断言，实测均挡不住合盖路径）：

| 电源 | 防睡件 | 虚拟屏 | 机器 | 屏幕 | 证据 |
|---|---|---|---|---|---|
| 插电 | 无 | 无 | 睡 | — | 常识 |
| 插电 | 断言 | 无 | 未观测 | 未观测 | **空格子**（只跑 caffeinate 的用户；只影响定位论述措辞，两种可能答案都指向需要本产品） |
| 插电 | 闸 | 无 | 不睡 | 亮 | 用户记忆（0.3.4 痛点形态） |
| 插电 | 断言 | ✓ | 不睡 | 熄灭 | 本机多日实测（=插电档） |
| 电池 | 无/断言 | 无/✓ | 睡 | — | 20:37 实测（Clamshell Sleep，断言+虚拟屏在场仍睡） |
| 电池 | 闸 | 无 | 不睡（推断） | 亮（推断） | 未观测 |
| 电池 | 闸 | ✓ | 不睡（推断） | 熄灭 | **留观察**（=电池档·日常使用自然验证） |

**四层分析框架**：层一机制层（macOS 电源管理规则：睡眠触发路径×各路径有效件——回答为什么）；层二配置层（上表——回答这台机器会怎样，产品设计在此完成）；层三轨迹层（合盖后的时间函数：醒着→电池掉电→耗尽；睡着→维护睡眠→深度休眠——用户报「挂一夜死了」先在此归因）；层四外推层（单机样本→用户群承诺分级：机制保证的/本机实测的/留余量收反馈的——README 措辞按此分级）。

**定位（用户定调）**：首要用户=携带电脑移动的人（默认电池档）；第二类=电脑不挪窝的插电用户（插电档，虚拟屏是他们的刚需熄屏件——插电+断言+无虚拟屏时即使不睡也屏幕亮着）。分工：本线以伙伴为主推进，用户只做用户侧动作（密码/物理合盖/观察/收货信号）。

## 2026-11-22 v0.3.7 发版（GitHub Release + DMG；对外词汇改效果语言）

- **验证收口**：测试 A 历史判定 PASS（11-14 以来每晚零入睡）；测试 B 由 11-22 晨隐式证据判 PASS（10:19:32–10:35:31 合盖 15 分 59 秒，pmset 零入睡、引擎进程连续——vd-engine.log 的 mode-guard 内屏离线/回归记录可作盖子开合判读源，后续此类验证无需用户回忆）。T1 格（电池+闸+合盖→不睡）实证落定，合盖结果矩阵不再有留观察格。
- **发版前文案定稿（用户三轮定调）**：对外词汇从机制语言改效果语言——「保活」→「合盖不睡眠」；「电池档/插电档」→「任何情况都不睡 / 只在充电时不睡」（选项缩进挂开关下，不再有档位分组；内部值 battery/plugged 不变）。定调过程实证：普通人对「充电」的语义=插着线（宽泛化），文案按读者语义不按技术定义。菜单/CLI/README 中英同步，commit 173eb74。
- **发布**：tag v0.3.7，Release 页 https://github.com/zhangweijian97/ClamAwake/releases/tag/v0.3.7 （稳定版，DMG 附件，notes 用新词形）。0.3.5/0.3.6 不单独发（其变更全部含于 0.3.7）。
- **换装**：/Applications 已换新构建（quit → ditto → 重开，resumeKeepAliveOnLaunch 自动恢复保活），核对 mode=battery / protecting=yes / 新虚拟屏 id=137。
- **冒烟注意（新增坑）**：`dist/.../MacOS/ClamAwake` 无参数=GUI 分支会拉起第二实例挂住冒烟——usage 冒烟要传假命令参数（`__usage_probe__`，exit 2 分支打印 usage）。strings 对中文字符串常量无效，冒烟以运行时输出为准。

## 2026-11-22 晚 0.3.8：授权语义回退（闸随保活生灭）+ 撤闸链修复

用户体感「开关不需要密码」触发调查：0.3.7 档位重构（0fda577）主动删除 phase 观察 sink（闸常驻，密码只在换档——当时为解决 0.3.5 每次开关弹窗的痛点，实施单有记录）——**有意识设计，不是 bug**；但闸常驻的代价在 agent 面出现后暴露：①关保活后 SleepDisabled=1 残留，用户「关掉=恢复默认睡眠」预期被违背；②agent 收尾判据失效（protecting=no 不等于系统干净）。**决策：回退到闸随保活生灭**（5b92336+7eedbd8）：开关各弹一次授权（闸已在免弹）、换装弹两次；stop/quit/引擎意外死三路撤闸（phase 变化沿统一触发，quit 挂起退出）；quit 清 resume 键（用户主动退出的正确语义），换装恢复职责归 install.sh（quit 前记 protecting，重开后 start 恢复——受弹窗时序影响，agent 兜底句已进说明书安装段「装完确认 protecting=yes」）。文案六处对齐（usage/菜单/SKILL/README 中英/guide 卡收尾判据=protecting=no 且 sleep_guard=off 才算收干净）。实弹验证：stop 撤闸 1→0 过。HANDOFF 0.3.7 段缺档位重构记录（0fda577）——本段补记。

## 2026-11-22 深夜 0.3.8 后续四连修（goal-088256 链+goal-1e0095）
授权语义回退后连续修复：①关闭原子化（50397cc，先撤闸后停引擎，不允许=回滚）②setEnabled 主路径接住 whenDone（0ea6205，撤闸成功但 finishStop 不执行的一行修复）③开启原子化（f6dbecd，对称回滚+切档防御）④**两拍授权预告协议**（ac5d190，goal-1e0095：battery 档 stop/start/toggle 将弹窗时第一拍输出 needs_user_auth=yes+exit 5 不弹窗，agent 转达用户后 5 分钟内同命令重跑才真正弹窗；install.sh 同协议；mode/quit 未覆盖留观察）。三步实弹（关闭侧）全过；两拍第二拍实弹与 mode/quit 覆盖留验。**抽验判例：验两拍分流必须新 app 实例接控制端口——新 CLI 对装着的旧 app 发命令会绕过分流直触弹窗（本次抽验事故：多弹一次窗，已清）**。

## 2026-11-23 两拍第二拍实弹全链通过（goal-1e0095 收口）
第二拍实弹（用户在场输密码）三个面全过：① install.sh 换装侧两拍（预告→重跑→执行→用毕清标记）；② CLI stop 侧（预告+零变化→重跑弹窗撤闸→异步落定 finishStop）；③ CLI start 侧（预告+零变化→重跑弹窗上闸→落定复读 running/protecting=yes/sleep_guard=on）。验证过程中：
- **真 bug 修复（ecd4044）**：两拍标记 defaults write 用 -float，defaults read 显示科学计数法（1.79e+09），shell 数字校验拒收→第二拍永远退回第一拍无限循环。冒烟只验了第一拍输出形态，重跑实弹才暴露。修复=两侧写型统一 int（install.sh + Control.swift）；单测+实弹全过。
- **判读纪律（9c17825 说明书句）**：授权飞行中的 status 是快照——第二拍返回时弹窗还在等输密码，status 是飞行前旧值，「进行中」不是「没做」；落定后重跑 status 读 protecting/sleep_guard 终态。实弹中被抢读误导，差点误判撤闸失效。
- **install.sh 无参数=下载 Release latest 的坑**：0.3.8 未发版时无参数跑 install.sh 会把 v0.3.7 装回来（降级）。发版前本地测试必须传本地 DMG 路径（`sh scripts/install.sh dist/ClamAwake.dmg`）。
- **mode/quit 现状确认（代码级）**：guardPrompt 只认 start/stop/toggle——mode 切换与 quit 撤闸/补闸弹窗前无预告（不经两拍）。是否纳入两拍=改进候选，留后续判断。
- 终态读数：0.3.8 装机（Info.plist=0.3.8+usage 两拍教学句+readme 完整输出），保活恢复 running/protecting=yes/sleep_guard=on。

## 画布降档 0.3.9（2026-11-29，goal-40dafe）

合盖后画布成整机唯一显示器，WindowServer 合成量∝像素数，HiDPI 的 3600×2338 让 WS 恒定满核（~1.06 核）过热（11-28 00:19 阶跃起 33+ 小时）。**定案=去 --hidpi**：物理像素 1800×1169（1/4），逻辑布局不变，画布无人眼看。commit c28fb21（六文件：spawn 参数/版本三处/README 中英）；本机已装 0.3.9 并重启引擎（进程参数无 --hidpi、独立态 CG 读回 1800×1169 hidpi=false）。同批：deploy plist 去 --hidpi、构建/vd-engine 重建同步（ swiftc -O src/vd-engine.swift -o 构建/vd-engine）。**验证即实验**：明早读 thermal 夜段读数——合盖态 WS 预期 106%→~25-30%；若仍 ~106%＝假设错，回滚 c28fb21 另归因。遗留两小缺陷另建卡跟踪（quit 后进程不退只能 kill -9、guard 日志「HiDPI」后缀硬编码）。调查依据：调查/画布渲染勘察与实验设计-20261129.md。

## 0.3.10（2026-11-29，goal-18c348；已发版）

承接 0.3.9 遗留的两小缺陷（quit 后进程不退只能 kill -9、guard 日志 HiDPI 后缀硬编码），commit `a48ed16`：

- **quit/SIGTERM 完整退出链修复**：根因＝CLI `quit` 经 `DispatchQueue.main.async` 调 `NSApp.terminate`，AppKit 对 `.terminateLater` 会在主队列排水内部再套事件循环等回话，而排水不可重入——排在主队列的 reply 永远排不上水（自死锁），信号 handler 同在主队列被一起饿死（`kill -TERM` 表现为被忽略）。修复：quit 改 `RunLoop.main.perform(inModes: [.common])`；信号 handler 接完整退出路径（停引擎＋撤闸走 `prepareForTermination`＋`RunLoop.perform` 调 terminate＋全局队列 10s `exit(0)` 兜底＋SIGINT/SIGTERM 同到只走一次）；phase 沿关侧在退出收尾期间不再触发撤闸（`beginTermination` 标记），避免与 `prepareForTermination` 叠加成「取消后重试弹窗」，保住「用户取消也照退」。
- **guard 日志 HiDPI 后缀**：按目标模式动态生成（由像素/点数倍数推导），902 模式正常行与 925 重设成功行两处同修；非 HiDPI 档不再误导读数。
- **版本**：engineVersion / APP_VERSION+CFBundleVersion / 菜单文字三处同步 0.3.10。
- **发版核对（2026-12-28 只读）**：tag `v0.3.10` 在 `a48ed16`；GitHub Release v0.3.10 已发布（2026-11-29T15:31:56Z），资产只有 `ClamAwake-0.3.10.zip`（无 `ClamAwake.dmg` / `install.sh`）；`/Applications/ClamAwake.app` 为 0.3.10。README/`install.sh` 期望的 `releases/latest/download/ClamAwake.dmg` 与 `install.sh` 资产当前在 latest 缺失，发 0.3.11 时须一并补齐（见 docs/DISTRIBUTION.md）。

## 0.3.11（2026-12-28，goal-0d5d0f；代码/测试已本地提交 `4c09dfd`，文档已随本地提交落地（未 push）；未 push/未发版）

吸收 LidKeep 优点：**自动停止（电量阈值 / 热压力 / 倒计时）＋开启前预检＋文档全套**。依据：`调查/LidKeep优点吸收-20261228.md`（§2.6 校验点）、`设计/2026-12-28-LidKeep优点吸收实施单.md`（已同步最终实现）。

- **策略层（`shell/Sources/ClamAwake/StopRules.swift`，纯策略可单测）**：判定顺序热压力 → 倒计时 → 电量；电量默认开 20%、仅用电池、`percent <= 阈值` 触发、范围 5–95、向下取整、读不到不触发；热压力默认开、serious/critical 触发、未知枚举按 serious、不可调阈值；倒计时默认关、1–1440 分钟、单调时钟 `ProcessInfo.systemUptime`、运行中改时长从头计时、改电量/热规则不重置。只在 `running`（`protecting=yes`）评估：进入 running 立即一次＋5s 轮询＋电源/热状态通知＋运行中改规则即时评估。
- **开启前预检**：保活已 `running`/`starting` 时 `start` 是纯空操作（不跑预检、不清 `lastAutoStop`、不发通知、不写日志）；否则 `startKeepAlive` 在 `engine.start()` 前用同一策略（`deadline=nil`，只看电量/热压力）评估，越线则拒开——不建屏、不弹授权、不弹两拍预告；写 `last_auto_stop` 与 `lastStopWasPreflight=true`、日志 `start-blocked reason=<reason> <读数>`、best-effort 通知，并 `ControlAuth.consume()` 清旧两拍标记（条件恢复后下一次 `start` 重新 `exit 5` 预告）；不写也不清 `resumeKeepAliveOnLaunch`（既有 true 保留，下次启动条件满足时再试）；`resumeKeepAliveOnLaunch` 恢复同过预检。
- **自动停止收尾边界**：`performAutoStop` 置 `skipNextReleaseOnInactive` 后走 `finishStop`（停引擎＋清 resume 键），**不自动弹撤闸授权窗**；phase 沿跳过 `releaseGuardIfNeeded`。插电档完整停止、零授权、无残留；电池档 `sleep_guard=on` 保留为残留，由既有菜单「恢复系统睡眠默认」出口或下次手动 `stop`/`quit` 收（残留态 `protecting=no` + `sleep_guard=on` 再 `stop` 只撤闸，取消=闸仍在、保活仍停；运行中手动 stop 取消才是「关闭未发生、保活还在跑」）。低电量阈值在电池档不构成防过放保护；热压力停止只卸载虚拟屏负载。已知极端窗口：电池档补闸提示在途时触发自动停止、用户稍后允许 → 引擎已停、闸残留（按不自动撤闸边界记录）。
- **表面**：`status` 末尾新增 `battery_stop` / `thermal_stop` / `countdown` / `countdown_remaining` / `last_auto_stop`；CLI 新增 `battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1-1440>`（`0` 等价 `off`；不弹窗、不进两拍；三面已统一）；菜单新增「自动停止」子菜单（电量开关/预设档位、过热开关、倒计时预设）＋顶部「上次自动停止：…」（真自动停止）/「上次未开启：…」（预检拒开）/倒计时剩余；事件日志 `~/Library/Logs/ClamAwake/shell.log` 单行 `auto-stop reason=<reason> <key=value 读数>` / `start-blocked reason=<reason> <读数>`（无字面 `detail` 字段；每次拒开都写一行）；通知 best-effort（`osascript display notification`，不作判读依据）。`last_auto_stop` 仅进程内有效，重启即空，同时承载自动停止与预检拒开两种原因（区分看菜单文案与日志行，运行中 `start` 不改它）；倒计时截止只存内存，app 重启/恢复从进入 running 重新起算。退出收尾（quit/SIGTERM）不清 `resumeKeepAliveOnLaunch`（保留 true 供下次启动恢复），只有 `finishStop()`（手动关闭成立/自动停止/补闸被拒回滚）清 false。
- **测试钩子**：`CLAMAWAKE_TEST_BATTERY_PERCENT`、`CLAMAWAKE_TEST_ON_BATTERY`（仅 1/0/true/false；空串/非法按未设）、`CLAMAWAKE_TEST_THERMAL`、`CLAMAWAKE_TEST_SLEEP_GUARD=on|off`（假闸：只改内存、不碰 pmset/不弹窗）、`CLAMAWAKE_TEST_PORT`（独立控制端口，默认生产 `com.clamawake.app.control`）、`CLAMAWAKE_TEST_LOG_DIR`（仅测试环境变量，见 docs/MAINTENANCE.md）。
- **评审与修复（2026-12-28 20:10 独立评审，20:26–20:35 修复复核；评审记录 `评审记录/2026-12-28-LidKeep优点吸收评审.md`）**：无 Critical；3 Important（I-1 运行中 `start` 幂等、I-2 预检清两拍标记、I-3 假闸测试覆盖）与 10 Minor 已修/已改文档（详见设计单 §七）。
- **验证（2026-12-28 20:26–20:35 复核）**：`swift test --package-path shell` **15 例全过**（StopRulesTests 12：策略边界/顺序/校验/取整/环境变量解析；AutoStopMenuTests 3：真实 `NSMenu` 结构/勾选态/action 改写配置）；`bash shell/Tests/Integration/auto-stop-e2e.sh` **98 项全过**（独立 bundle id + 独立控制端口 + 假闸；可与生产 app 并存、不发命令给它；覆盖倒计时改值重计/取消/到点、电池阈值运行中触发、热压力预检/运行中触发、预检拒开、规则关闭不误停、配置持久化、电池档假闸下自动停止不自动撤闸且手动 stop 撤闸、预检清两拍标记与条件恢复后重新 exit 5、resume 预检与倒计时重起算、运行中 start 幂等、引擎退出与日志读数；`SleepDisabled` 未变、生产 pid 不变）。**`--selftest` 本轮未跑**（生产 app 在保活、有虚拟屏，避免双虚拟屏干扰；待空闲后补测），**CUA 真点菜单未做**（独立测试实例授权请求超时，不重试；菜单改由 NSMenu 单测核对），**过夜级验证、电池档真实低电、真实热压力场景、真实 pmset 授权窗、跨系统睡眠的倒计时语义均未实机验证**，见 docs/ACCEPTANCE.md §4/§7。
- **文档**：新建 `docs/ARCHITECTURE.md`、`docs/ACCEPTANCE.md`、`docs/DISTRIBUTION.md`、`docs/MAINTENANCE.md`、`SECURITY.md`；README×2、`skills/clamawake/SKILL.md`、`AgentReadme.swift` 三面同向同步自动停止命令/字段/预检/电池档残留/收尾判据；`设计/2026-11-22-agent面0.3.8实施单.md` 顶部加历史注记（`guide`/`AgentGuide` 已被 `readme`/`AgentReadme` 取代）。
- **候选⑤不吸收**：公证签名分发＋后台自动更新需付费 Apple Developer 账号/证书/公证凭据、Sparkle 与签名 update feed；项目与本机当前无账号证据，属用户发布身份决策，另立卡待拍板。崩溃/断电残留自愈仍归 `goal-18b9e3`；未引入 root 守护进程、未改 pmset 授权模型。
- **当前状态（2026-12-28）**：0.3.11 四值已 bump（`engineVersion` / `APP_VERSION` / `CFBundleVersion=11` / 菜单文字），**代码/测试/设计单/调查/评审记录已本地提交 `4c09dfd`；文档已随本地提交落地（未 push）**；`dist/ClamAwake.app` 已用最终 `AgentReadme` 重建为 0.3.11（20:57；`vd-engine version`=0.3.11、Plist 0.3.11/11、`ClamAwake readme | grep -c 自动停止`=5、`__usage_probe__` exit 2）；**未 push、未 tag、未发 Release、未换装 `/Applications`（仍 0.3.10）**；`dist/ClamAwake.dmg` 仍是 11-23 旧产物（未重建）。发版动作见 docs/DISTRIBUTION.md §5。

## 0.4.0（2026-12-29，goal-c728ed + goal-18b9e3；开关免密 B：root 掌闸服务 + desired 自动恢复 + 测试钩子四条件代码签名门禁；**含独立评审 C-1/C-2/I-1..I-5/M-1..M-6 修复；复评已通过（spec ✅ 通过（附发布前条件）/ 质量 approved）；e2e 已收口；已本地换装 0.4.0（2026-12-29 15:21）并完成部分实机验收（B/D/G）；未 push、未 tag、未发 Release；待点验 C/E/F/H/I/J/K/L/M/N 与发版（待用户决定）**）

吸收 LidKeep「安装时一次授权 + root 服务」：新增 root LaunchDaemon `com.clamawake.gate`（只接受 hold/release/state；固定 pmset 参数；连接即租约；断连/崩溃/开机对账自动撤闸）＋ Hardened Runtime + CDHash 锁定（pin）＋ App 内确认窗（电池档 CLI 两拍，点允许免密）＋ 回退 osascript 密码路径（未安装/不可用/不匹配）。设计单：`设计/2026-12-29-开关免密-B-root掌闸服务实施单.md`（文末 §17 含实施结果/偏差/读数 + §17.5 评审修复记录；复评与最终读数已回填；实机验收部分完成（B/D/G），其余待点验）；独立评审：`评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`（Critical 2：C-1/C-2；Important 5：I-1..I-5；Minor 6）；目标卡 `goal-c728ed`（开关免密 B）、`goal-18b9e3`（崩溃/断电残留闸自愈——服务模式落地）。

- **架构与机制**：`ClamAwakeGateCore`（协议/requirement/路径）、`ClamAwakeGateService`（租约账本/状态存储/pmset/daemon 库）、`ClamAwakeGate`（生产 daemon，只认固定路径、不读环境变量）、`ClamAwakeGateTestHost`（仅测试）。daemon plist 由 `gate-service.sh` 生成（`RunAtLoad=true`、`KeepAlive{SuccessfulExit:false}`、`MachServices`、`ExitTimeOut=10`、stdio 日志）；空闲 5s 退出、非零退出由 launchd 重启并启动对账。`state.plist` 记 `gate_owned`/`desired`/`updated_at`；写前日志不变量（pmset 1 前先写 owned=true+desired=true；pmset 0 前先落 desired=false）覆盖任意崩溃点；state 损坏按 owned 撤闸、desired 按 false 写回。
- **desired 自动恢复授权（task-4 核心 + 评审 C-2 加固）**：唯一授权凭证是 root `state.plist` 的 `desired`；本地 `resumeKeepAliveOnLaunch`/`keepAliveMode` 只是提示。显式 hold（确认窗允许/菜单开启/已核 desired 的 resume/reconnect/adopt）→ true；显式 release（stop/quit/自动停止/mode plugged/引擎收尾/回滚/卸载前；含无闸时的 release-sweep）→ false；断连/daemon 重启/开机对账不清 desired。`desired=false` 时伪造 `defaults write … resumeKeepAliveOnLaunch true` 不启动、不 hold、不弹窗，清本地键并记 `resume-denied reason=desired-false`；desired 读不到 fail-closed（`resume-deferred reason=desired-unknown`）。**C-2**：`.resume` 决策签发 `GateResumeTicket`（绑定 decision/mode/路径/desired），真正 hold 前再读一次 `state.desired`（非 true 不 hold）；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；`fallback→ready` 不转服务无确认 hold；2.5s 重试每次重评 desired/mode。服务模式 **quit 后不自动恢复**（stop/自动停止/mode plugged 后同理）；**评审 I-2**：`--was-gate-on`/`--desired`/`--resume-desired` 退役为兼容参数，root 自读旧 state 与实际 pmset 计算 `resume_desired`：仅旧 state 有效且 `desired=true` 且 `gate_owned=true` → 1；旧 0.3.11 首次升级、残留闸、仅 plugged、App 未运行、state 损坏 → 0（安全优先；`resume_desired=0` 时 install.sh 删本地 resume 键、不自动恢复，需手动开启）。
- **安装/升级/卸载（评审 I-2/I-3/I-4/`M-4` 后）**：`install.sh` 两拍（首跑 exit 5 → 转达 prompt_text → 5 分钟内重跑 → 一次管理员授权）调 DMG 内 `gate-service.sh replace --staged-app <staged> --target /Applications/ClamAwake.app`（不再传旧状态参数）；退出码 0/1/2/4/5。root 事务：先把 App/staged App 整包复制到 root 属主 `mktemp -d` 暂存区（700）并对 root 副本验签（签名/runtime/identifier/版本/CDHash）、载荷另留 root 副本并在落盘前复验；自读旧 state 与实际 pmset：`resume_desired` 按 I-2 规则计算；若实际 `SleepDisabled=1` 或旧 state owned（含损坏）先 `pmset 0` 并核对（I-4）；暂存区内换位（无 `.new.$$`/`.old.$$`）；装 daemon/plist/pin/state（state desired=`resume_desired`）→ bootstrap → 校验 `launchctl print`/pin/磁盘 hash/`SleepDisabled=0` → 输出 `gate_install=ok … resume_desired=0|1`；`install.sh` 只据 root 输出写/删本地 resume 键（未自动恢复时删除键、不自动拉起）。`--uninstall` 两拍 + 一次授权，**固定内联 root 命令**（不执行 App 内脚本）并核对删除/`SleepDisabled=0`/无残留；未装服务（pin/plist/daemon/目录/日志均无）时 `gate_service=not_installed` exit 0。手工 DMG：拖入 `/Applications` 后先回退密码路径；菜单「掌闸服务」→安装/修复/卸载（菜单路径仍执行 App 内 `gate-service.sh`，I-3 残余风险）；安装期间维护窗口抑制回滚，装完 adopt hold。旧 0.3.11 首次升级不自动恢复保活（`resume_desired=0`，root 先清残留闸），需手动 `start`/菜单开启。
- **App / CLI**：`GatePolicy`（两拍/确认/取消终态/启动恢复判定纯策略）、`GateServiceClient`（NSXPC 生产 `.privileged`；仅测试服务名覆盖时用用户域连接——gui 域 LaunchAgent 实测 `.privileged` lookup error 3）、`GateConfirmDialog`（NSAlert 允许/取消/120s 超时、单窗替换、置前）、`GateController`（管闸状态机/回退/确认/重连/维护窗口/adopt/安装卸载）；`SleepGuard` 缩为回退执行器。CLI：`start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit` 凡改闸均两拍；第二拍立即返回快照，轮询 `status` 到 `gate_pending=` 空 + `gate_last_result` 落定。`status` 追加 `gate_service`/`gate_lease`/`gate_pending`/`gate_last_result`/`gate_desired`；事件日志 `shell.log` 新增 `gate-*`/`resume-*`。自动停止/引擎收尾/退出收尾在服务模式自动 release（desired 清 0），回退模式保留 0.3.11 边界。
- **测试钩子四条件门禁（评审 C-1 修复后）**：全部 `CLAMAWAKE_TEST_*` 仅当 ① `CLAMAWAKE_TEST_PORT` 非空、② `Bundle.main.bundleIdentifier` 非 nil 且 ≠ `com.clamawake.app`、③ 本进程代码签名 identifier（SecCodeCopySelf）== bundle id、④ 代码签名 identifier ≠ 生产 id 时生效；**symlink/裸路径启动真构建（bundle id=nil）、改 Info.plist 不重签均不激活钩子**；测试副本改 bundle id 并重签 runtime 才可用。`TestEnvironment.evaluate` 纯函数 + 启动单次求值，读取点统一走它。12 变量：PORT/SLEEP_GUARD/LOG_DIR/BATTERY_PERCENT/ON_BATTERY/THERMAL/ENGINE_PATH/ENGINE_FAKE_RUNNING/GATE_SERVICE/GATE_PIN/GATE_FILE/GATE_CONFIRM。`install.sh` 测试接缝 `CLAWAKE_INSTALL_APP`/`CLAWAKE_SYSTEM_ROOT`、`gate-service.sh --test-root`（仅非 root 可用）。生产 daemon 不读 env；测试 host 仅显式参数、不入 App。`GateConfirmDialog` 自动应答/假引擎/假闸只在测试签名副本生效。
- **独立评审与修复（2026-12-29 下午；task-9/task-10 实施，e2e task-11 已收口）**：评审记录 `评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`（**首轮**）判 spec 不合规 / needs-fixes，发现 Critical 2（**C-1** symlink/裸路径启动真构建 → bundle id=nil → 测试钩子生效 → 确认窗自动应答可静默开闸；**C-2** `.resume` 决策后不重核 desired，allowPlugged/fallback→ready/重试可无确认 hold）+ Important 5（**I-1** 重连期间 CLI 确认取消→重连终止、保护丢失、`gate_pending=apply` 卡死；**I-2** install.sh 以无鉴权 status 文本决定 `--resume-desired` 可被伪造 → root 写 desired=true 自动开闸；**I-3** root 执行用户可写 App 脚本/校验-拷贝 TOCTOU/可预测临时名/卸载优先跑 App 脚本；**I-4** install/replace 不清实际残留闸、verify 不核 `SleepDisabled`；**I-5/M-6** 文档机制错误：改 Info.plist/内容不改 CDHash、被拒来自 SecCode 有效性/资源封条、测试钩子门禁非代码签名绑定）+ Minor（M-1 toggle source、M-2 两拍通配、M-3 probe 重试未实现、M-4 内联卸载/进程匹配松点、M-5 复验 preflight/gate_desired 更新、M-6 文档）。**修复**：C-1 四条件代码签名门禁；C-2 票据 + hold 前现读 desired + 重试重评；I-1 重连中 CLI 取消不终止重连（允许后才取消；失败 `restoreReconnectIfNeeded`）；I-2 root 自读旧 state + 实际 pmset 计算 `resume_desired`（旧参数退役）；I-3 root 暂存区复制/验签/落盘前复验、暂存区内换位、`install.sh --uninstall` 固定内联并校验删除、pgrep/pkill 按可执行路径锚定；I-4 `need_clear` 含 `gate_is_on`、`verify_installation`/卸载核 `SleepDisabled=0`（与 D11/§6.3 对齐）；M-1/M-2/M-3/M-5 已修（toggle source=toggle、无 action 视为未预告、probe 重试一次总 ≤ ~1.15s、hold 复验含 preflight 且失败更新 gate_desired）；I-5/M-6 文档已重写 SECURITY §2/§3/§7 与相关页。**e2e 回归（task-11，已收口）**：场景 20 = C-2 回归（desired=false + resume=true + plugged 启动、假引擎缺失触发 2.5s 重试、重试前改 battery 并提供引擎 → 重评得 `resume-denied reason=desired-false`，全程 `CONFIRM=cancel` 无 `gate-confirm`/无 hold/无 `pmset-write 1`、gate=0、state desired=false、resume 键清）；场景 21 = I-1 回归（battery 租约持有 → 停 host 并以 `--fail-write` host 拉起使重连持续失败、`gate_pending=apply`/lease=none/gate=0 → `kill -9` host 由 launchd 拉起（LaunchAgent 增 `ThrottleInterval=1`）→ CLI `stop` 两拍且确认窗 cancel → 恢复普通 host → `gate-confirm release stop cancelled`、`gate-lease-restored`、重连 hold 成功，终态 `protecting=yes`/`sleep_guard=on`/`gate_lease=held`/`gate_pending` 空/`applied`/gate=1/desired=true 保持 1.2s，无 `gate-lease-lost rollback`）；**C-1 处理**：e2e 不启动 symlink/裸路径测试 App（钩子失效会回退生产控制端口/pin/日志路径，风险大不硬加），负例由 `GateEnvironmentTests.testCodeSigningBindingRegressionCases`（nil bundleID、codeID≠bundleID、生产 id、缺 codeID 等）+ 评审独立复验覆盖，e2e 场景 1 新增静态只读断言「两测试 App 的 `codesign` identifier == bundle id、生产 App identifier == `com.clamawake.app`」。**复评（评审记录「复评（修复后）」2026-12-29 14:48–15:12；已通过）**：spec 合规 ✅ **通过（附发布前条件）**；质量 **approved**（Minor 记 ledger）；新增 Critical **0** / Important **0**；上轮 C-1、C-2、I-1、I-2、I-4、I-5 关闭、I-3 可修部分关闭（ad-hoc 残余已登记）、M-1..M-6 全关闭；**新增 Minor 3 + 测试观察 1**：Minor-1 `attemptResumeStart` 的 `.defer` 分支调用 `scheduleResumeRetry` 但重试 guard 只在 `phase==.failed` 触发（`.defer` 未启动引擎、重试实际不发生；效果仍 fail-closed：不启动、保留键、下次启动重试）；Minor-2 in-app install 的 `verify_installation` 仍用原用户路径 App 计算 client hash（非 root 暂存副本；安装期间原 App 被改动会在写入后 verify 失败，safe-fail 但需修复状态）；Minor-3（测试装置）e2e/auto-stop 测试 defaults 域固定（`com.clamawake.app.e2e.gate`/`.e2e`）且 e2e 清理全局 `pkill -KILL -x ClamAwakeGateTestHost`，多实例并发互踩（实测 3 实例并发致 4 项假 FAIL），建议域带 `$$` 或单实例锁；Minor-4（低）in-app 安装/替换在保护中也先 `pmset 0` 再 adopt 重新 hold（旧设计 §6.5「闸不中断」→ 短暂停止；安全方向，§17.5 已登记）。**C-1/C-2 独立隔离实证在新构建 `365d0487…` 上通过**：symlink 真构建启动时测试端口无回复、测试 host 0 条 client-accepted/hold/pmset-write、假闸=0、假引擎未运行；C-2 对照：desired=false+plugged 改 battery 重试 → `resume-denied reason=desired-false`、无 hold/无 `pmset-write`/无确认窗、resume 键清。**发布前条件**：① 15:00 最终构建单实例全量 e2e 复跑与 docs 回填（**已完成**：15:00 构建单实例复跑 1016/0（`/tmp/clamawake-e2e-final5.log` 15:17）、auto-stop 98/0、install-test 572/572、swift test 202/202、DMG 核对；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效；docs 已回填）；② **剩余**：用户在场实机验收 A–N。**AgentReadme.swift/install.sh 旧口径已在 14:54–14:55 同步**（`readme` 76 行、install.sh prompt_text 不再承诺自动恢复；三面 grep 已重跑）。
- **关键文件**：`shell/Sources/ClamAwakeGateCore/{GateProtocol,GateRequirement,GatePaths}.swift`；`shell/Sources/ClamAwakeGateService/{LeaseLedger,GateStore,PMSet,GateDaemon}.swift`；`shell/Sources/ClamAwakeGate/main.swift`；`shell/Sources/ClamAwake/{GatePolicy,GateServiceClient,GateConfirmDialog,GateController}.swift`、`SleepGuard.swift`、`EngineController.swift`、`ClamAwakeApp.swift`、`Control.swift`、`AgentReadme.swift`；`shell/Resources/Gate/gate-service.sh`；`scripts/{build-app.sh,make-dmg.sh,install.sh}`；`src/vd-engine.swift`（仅版本 0.4.0）；测试 `shell/Tests/ClamAwakeGateTests/*`、`ClamAwakeTests/Gate{Policy,State,Environment}Tests.swift`、`Integration/{gate-install-test.sh,gate-service-e2e.sh,auto-stop-e2e.sh,GateTestSupport/{fake-engine.sh,GateTestSupport.sh,gate-xpc-probe.swift}}`；评审 `评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`；文档 README×2、SKILL、docs×4、SECURITY、本 HANDOFF、设计单 §17（含 §17.5）。
- **收口修复（e2e-dev 首轮收口，3 条）**：① `GateServiceClient`：gui 域 LaunchAgent 下 `NSXPCConnection(.privileged)` lookup error 3 → 仅测试服务名覆盖时改用用户域连接，生产仍 `.privileged`；② 真 bug：daemon 被 `kill -9` 后 launchd 快速重启只触发 `interruptionHandler`、不触发 `invalidationHandler` → 租约未判失效/不重连/不回滚；已补 `interruptionHandler` 同走 `leaseConnectionInvalidated`（场景 11/19 修复后全绿）；③ 新增门禁变量 `CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING`（评审 C-1 后统一走四条件门禁）（测试 fake 模式需显式 `CLAMAWAKE_TEST_ENGINE_PATH` 指到 stub、绝不回退 bundled 真实 `vd-engine`；起 stub 直接 running、不调 CoreGraphics/不建虚拟屏）；`GateEnvironmentTests` Key 数 11→12。
- **测试口径与事故教训**：全部自动化集成（`gate-service-e2e.sh`/`auto-stop-e2e.sh`）使用 `GateTestSupport/fake-engine.sh` 假引擎 stub，**不启动真实 `vd-engine`、不建虚拟屏、不调 CoreGraphics/WindowServer**；真实 vd-engine 建屏/`--mirror-main` 归实机验收。测试 App 若起真实 vd-engine 并与生产虚拟屏并存，可能触发 macOS ColorSync/WindowServer 泄漏卡死（本次测试期间触发过一次、重启 Mac 后恢复，ColorSync profiles 238 未增）——**自动化测试禁止创建真实虚拟屏**；实机虚拟屏测试只在用户在场、无生产虚拟屏或可重启的时段做。
- **实机验收记录（2026-12-29 15:21–15:26，用户在场；已换装 0.4.0）**：
  - **B 升级安装（15:21，本地 DMG）**：`sh scripts/install.sh dist/ClamAwake.dmg` 两拍——首拍 exit 5（`needs_user_auth=yes` + prompt_text 新语义）；第二拍**一次管理员授权成功、无第二次密码窗、exit 0**。`/Applications/ClamAwake.app` 0.4.0(12)、CDHash `365d0487…`、runtime；`/Library/PrivilegedHelperTools/com.clamawake.gate` root:wheel 755、plist root:wheel 644 `RunAtLoad=true`；pin `client_cdhash=365d0487…`/`daemon_cdhash=1edf5651…`；state `{gate_owned:false, desired:false}`；`launchctl print system/com.clamawake.gate` 可见；`gate.log` 有 start / reconcile clean / self-check ok / client-accepted。装机后：`phase=stopped protecting=no sleep_guard=off gate_service=ready gate_desired=no`、`pmset SleepDisabled=0`、本地 `resumeKeepAliveOnLaunch` 键已删除、`keepAliveMode=battery`——符合 I-2（0.3.11 首次升级 `resume_desired=0`、不自动恢复、清残留闸）。
  - **D AI 两拍 + 确认窗（允许路径；15:22–15:24，用户点击）**：`start`（电池档、保护关闭）首拍 exit 5（prompt 含确认窗/无需管理员密码）；第二拍 exit 0，快照 `phase=running display_id=5 protecting=yes sleep_guard=off gate_pending=apply gate_desired=yes gate_last_result=` 空；用户点「允许」后（约 1s 轮询）→ `protecting=yes sleep_guard=on gate_lease=held gate_pending=` 空 `gate_last_result=applied gate_desired=yes`，**无管理员密码窗**。`stop`（运行中）首拍 exit 5、第二拍 exit 0（快照 `protecting=yes sleep_guard=on gate_lease=held gate_pending=apply gate_desired=no`）；允许后 → `phase=stopped protecting=no sleep_guard=off gate_lease=none gate_pending=` 空 `gate_last_result=applied gate_desired=no`。再次 `start` 两拍 + 允许 → `phase=running display_id=6 protecting=yes sleep_guard=on gate_lease=held gate_last_result=applied gate_desired=yes`。**取消/超时真窗未点验**（e2e 覆盖）。
  - **G 崩溃兜底 + 自动恢复（15:24–15:26）**：保护中（app pid 80835、display 6、`SleepDisabled=1`、resume 键=1）`kill -9 80835` → **≤0.25s 实测 `pmset SleepDisabled=0`**；`gate.log` `disconnect-release pid=80835 count=0 gate=0 desired=kept`；state `desired=true owned=false`。**已知残留（与旧版同源，后续卡）**：SIGKILL App 后其子进程 `vd-engine` 与 `caffeinate` 仍为孤儿（本次手工 TERM/KILL 清理后才重启；否则重启会有双虚拟屏/孤儿断言）。清理孤儿后 `open -b com.clamawake.app` 重启：`shell.log` `resume-allowed`；`gate.log` `hold pid=82043 count=1 gate=1 desired=true reason=resume`；`status`：`phase=running display_id=7 protecting=yes sleep_guard=on gate_lease=held gate_pending=` 空 `gate_last_result=applied gate_desired=yes`、`pmset=1`；**无确认窗**（desired=true 自动恢复）。
  - **未实机做（保持如实列出）**：C 菜单点击/右键（待用户顺手点验）、E `mode`/`quit` 真窗、F 其他命令逐项、H 自动停止真实场景、I 真实重启/断电、J 卸载/回退（脚本测试/单测覆盖）、K 手工 DMG 安装、L 复制/不匹配（e2e 覆盖）、M 卸载后清理、N 伪造 resume（e2e 覆盖）；GUI 对话框取消/超时真窗（e2e 覆盖）；G 的 daemon 被杀/bootout 与正常 quit 后不自动恢复（e2e 覆盖）。
  - **观察/已知限制**：装机后立即第一次 `status` 曾返回 `gate_service=unavailable`（daemon 刚 idle-exit/冷启动 + 打开 App 负载），重复探测后 ready；空闲退出后冷启动实测 **0.56s** 正常（`probe()` 重试 M-3 已存在；若复现可考虑提高 idle 超时/常驻）——列冷启动竞态观察，非阻断。SIGKILL App 后孤儿 `vd-engine`/`caffeinate` 见上（建议后续卡「崩溃后孤儿 vd-engine/caffeinate 清理」）。
- **实测读数（2026-12-29 复评后最终，15:00 构建）**：`swift test --package-path shell` **202/202**（`ClamAwakeTests` 105 + `ClamAwakeGateTests` 97）；`bash shell/Tests/Integration/gate-install-test.sh` **572/572（PASS=572 FAIL=0）**（含 prompt_text 新断言与内联卸载新语义；复评独立复跑 572/0）；`bash shell/Tests/Integration/gate-service-e2e.sh`（假引擎）**PASS=1016 / FAIL=0，场景 1–21 全绿**（**单实例**、14:44 构建；新增场景 20 C-2、场景 21 I-1；复评独立复跑 1016/0；**15:00 最终构建已单实例全量复跑 1016/0（`/tmp/clamawake-e2e-final5.log` 15:17，无并发、锁已生效）**）；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已实现（`gate-service-e2e.sh`/`auto-stop-e2e.sh` 共用；mkdir 原子锁+pid；陈旧锁自动清；trap 释放；第二实例 ABORT「另有 e2e 运行中，勿并发」）；`bash shell/Tests/Integration/auto-stop-e2e.sh`（假引擎）**PASS=98 / FAIL=0**（15:00 构建复跑，`/tmp/clamawake-autostop-final5.log`）；`scripts/build-app.sh`/`make-dmg.sh` 静态全过（0.4.0 / CFBundleVersion 12 / 协议 1；App/daemon/vd-engine 均 `adhoc,runtime`；Identifier 分别 `com.clamawake.app` / `com.clamawake.gate` / `vd-engine-…`；deep verify 通过；`gate-service.sh` 755；`vd-engine version`=0.4.0 arch=arm64）。**最终构建（15:00 重建，纳入 AgentReadme/install.sh 文字收尾）CDHash：App `365d0487d913bb85f3ce416a579274e212d43817`、daemon `1edf5651ff46899ac8f1c9038dd4397a61375073`**（14:44 构建 `476303c4…` 与更早 `f5c121b9…` 仅历史注记）。**DMG 15:00 用最终代码重建**，`hdiutil verify` VALID，挂载核对 DMG 内 App/daemon CDHash == dist（复评独立核对）。**换装前零影响核对（预装阶段基线，历史）**：`SleepDisabled=1`；生产 App pid **1640**、vd-engine pid **1645** 未变；`/Applications/ClamAwake.app` mtime=`1795960096`、sha256=`1f25882e76d887ceb80dd918daee651043673b3d7ae066a3eb311a765130a782` 未变；`/Library` 无 ClamAwake 新增；system 域无 `com.clamawake.gate`；gui 域无测试 job；无测试残留进程/tmp/默认域键；ColorSync profiles 238 未增、CPU ~2%/1%。TestHost 运行时首轮 51/51。**自动化集成使用假引擎 stub（不启动真实 vd-engine、不建虚拟屏）**；**测试运行注意：`gate-service-e2e.sh`/`auto-stop-e2e.sh` 不可并发（共享固定 defaults 域/全局 pkill 互踩）；e2e 已实现共用单实例锁 `/tmp/clamawake-gate-e2e.lock`（mkdir 原子锁+pid、陈旧锁自动清、trap 释放；并发 ABORT），须单实例串行**。
- **已知限制 / 未做**：**已本地换装 0.4.0（2026-12-29 15:21）并运行掌闸服务**（`/Applications/ClamAwake.app` 0.4.0(12) CDHash `365d0487…`；`/Library/PrivilegedHelperTools/com.clamawake.gate`、`/Library/LaunchDaemons/com.clamawake.gate.plist`、pin/state 均落地；`launchctl print system/com.clamawake.gate` 可见）；**未 push、未 tag、未发 Release**（发版待用户决定）；**独立复评已通过**（spec ✅ 附发布前条件 / 质量 approved；新增 Critical 0 / Important 0；新 Minor 3 + 观察 1 记 ledger；发布前条件：15:00 构建单实例全量 e2e 已收口（1016/0）；剩余实机验收 A–N）；**实机验收已部分完成（2026-12-29 15:21–15:26，用户在场）：B（install.sh 两拍 + 一次管理员授权，0.3.11 首次升级 `resume_desired=0`、清残留闸、不自动恢复）、D（AI 两拍 + 确认窗允许路径 start/stop/start、无管理员密码窗）、G（`kill -9` App ≤0.25s 撤闸、`disconnect-release … desired=kept`、清理孤儿后 `resume-allowed`+`hold reason=resume` 自动恢复无确认窗）已过**；**待点验**：C 菜单点击/右键（用户顺手点验）、E `mode`/`quit` 真窗、F 其他命令逐项、H 自动停止真实场景、I 真实重启/断电、J 卸载/回退、K 手工 DMG 安装、L 复制/不匹配、M 卸载后清理、N 伪造 resume、真窗取消/超时、G 的 daemon 被杀/bootout 与正常 quit 后不自动恢复；**已知限制/后续卡**：SIGKILL App 后子进程 `vd-engine`/`caffeinate` 仍为孤儿（本次手工清理；否则双虚拟屏/孤儿断言）——建议后续卡「崩溃后孤儿 vd-engine/caffeinate 清理」；**观察**：装机后首次 status 曾 `gate_service=unavailable`（冷启动竞态；空闲退出后冷启动 0.56s 正常）；**未 push、未 tag、未发 Release**（发版待用户决定）；**自动化 e2e 为假引擎版**；真实 vd-engine 建屏已实机验证（display 5/6/7），合盖 L3 仍待人工确认；回退模式保留 0.3.11 边界；`pmset -a disablesleep` 独占；ad-hoc 无 Developer ID，管理员授权无法密码学绑定载荷、in-app 安装/修复/卸载经管理员授权执行用户可写 App 内脚本（已做 root 暂存/复验/内联卸载等纵深防御，残余风险写进 SECURITY）；`--selftest` 本轮未跑、CUA 真点菜单未做（菜单点击待用户顺手点验）；AgentReadme.swift 已同步（`readme` 76 行，三面 grep 已重跑）；**新增 Minor ledger 非阻断**（`.defer` 重试不触发→仍 fail-closed；in-app verify 原路径 hash→safe-fail；测试装置并发互踩→单实例锁；in-app 安装先清闸→旧 §6.5 行为变化，安全方向）；**e2e 最终收尾读数已确认（15:00 构建单实例 1016/0、auto-stop 98/0、swift test 202/202、gate-install-test 572/572；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已实现）**。
- **下一步**：① 用户点验菜单（C 项：菜单开关/右键「任何情况都不睡（开关免密）」）；② 可选实机补验：自动停止（H）、卸载/回退（J）、手工 DMG（K）等，按用户时段；③ **后续卡：崩溃后孤儿 `vd-engine`/`caffeinate` 清理**（SIGKILL App 后遗留，需手工清理；与旧版同源，本次未覆盖）；④ 发版 `v0.4.0`（push → tag → GitHub Release，资产 `ClamAwake.dmg` + `install.sh`；先修 latest 资产清单）——**待用户决定**；发版后如有再构建需重钉服务；⑤ 候选⑤（Developer ID/公证/自动更新）另立卡；dsh-clamawake 插件内引擎版本同步随插件发版；⑥ 后续可清项：复评新增 Minor-1/2/4（见评审记录复评-4）与冷启动竞态观察（首次 status `unavailable`；0.56s 正常）。

## PKG 双击安装包（2026-12-29，goal-2c9b34）

- **做了什么**：新增 `scripts/make-pkg.sh` + `scripts/pkg/{preinstall,postinstall}`，产出 `dist/ClamAwake-0.4.1.pkg`（2.5M，0.4.1 build 13，pkgbuild+productbuild 退出码 0）。目的：升版安装走 Lulu 式双击 .pkg 体验，授权框在 Installer.app 内按指纹，替代 install.sh 的 osascript 密码框。
- **机制**：postinstall 是 root，**不走 osascript**，直接执行 `gate-service.sh replace --staged-app /Applications/ClamAwake.app --target /Applications/ClamAwake.app`——与 install.sh osascript 跑的是同一条 root 事务（暂存区验签换位、撤闸、重装掌闸服务、重钉 pin、自算 resume_desired）；preinstall 按可执行路径锚定停旧 App；用户域动作（resume 键/open/status）以 console 用户身份 sudo -u + launchctl asuser 执行；版本闸（CFBundleVersion == BUNDLE_VERSION）在 make-pkg.sh 构建期与 postinstall 双重生效。轮询超时不让安装失败（resume 键已落盘自愈）。详见 docs/DISTRIBUTION.md §10。
- **验证边界**：结构/语法/版本闸正反 dry-run 已过；**未做真实安装**（纪律：不触发授权框、不动 /Applications 与 /Library）——Installer 授权框形态、preinstall 真实停旧、replace 在安装环境下的完整事务、resume 落定，留待用户首次双击验。pkgbuild 在沙箱执行环境有无害的 `write: Permission denied`×4（连纯文本 payload 也出现，pkgbuild RC=0、包展开有效，判环境噪声非包问题）。
