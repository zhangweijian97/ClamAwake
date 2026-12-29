# ClamAwake — macOS 合盖不睡眠工具

**简体中文** | [English](README.en.md)

<p align="center"><img src="assets/AppIcon-1024.png" width="140" alt="ClamAwake"></p>

合盖之后，机器照常运行 AI / 长任务，屏幕熄灭。

> **给智能体（agent）**：被派来安装或驱动 ClamAwake 的，直接跳到 [For AI agents](#for-ai-agents)——那里是「安装 → 决策 → 验证 → 收尾」的完整执行路径，不需要读完这份手册。

文档：[架构](docs/ARCHITECTURE.md) · [验收](docs/ACCEPTANCE.md) · [分发](docs/DISTRIBUTION.md) · [维护](docs/MAINTENANCE.md) · [安全与漏洞报告](SECURITY.md)

## 解决什么问题

MacBook 合上盖子，macOS 默认直接进入睡眠——正在跑的 AI 任务、编译、下载全部中断。想让机器继续跑，让显示器睡眠也不行：屏幕一熄，截屏类的视觉采集拿到的就是纯黑画面。

ClamAwake 的做法：给系统接一块自建的虚拟屏，合盖后由虚拟屏接管显示、屏幕熄灭——机器照常跑，视觉采集不受影响。

## 安装与使用（普通用户）

0.4.0 起，ClamAwake 的安装与前几次开关行为分两种状态（看 `status` 的 `gate_service`）：

- **服务模式（`gate_service=ready`）**：安装时用一次管理员授权装好 root 掌闸服务 `com.clamawake.gate`；之后电池档（「任何情况都不睡」）的开关与退出走 App 内**确认窗**——点「允许」即可，**无需输入管理员密码**。服务只接受 ClamAwake 本体（CDHash 锁定）发来的 hold/release/state，只写固定参数的 `pmset -a disablesleep 0|1`。
- **回退模式（`gate_service=not_installed|unavailable|mismatch`）**：未装服务或服务异常时自动回退 0.3.11 行为——改闸时弹系统管理员密码窗；两拍预告仍在。

三步（PKG 安装，0.4.1 起主通道）：

1. 从 [Releases](../../releases) 下载最新的 `ClamAwake-<版本>.pkg`，双击；
2. 安装器里授权一次（Touch ID 或密码）——期间自动完成：替换应用、安装 root 掌闸服务、拉起 App（升版自动重装服务，无版本回退坑）；
3. 菜单栏出现贝壳图标 →「开启合盖不睡眠」，完成。之后合盖：机器继续跑任务，屏幕熄灭；点「关闭合盖不睡眠」或退出应用即恢复原状。

> 免签分发（ad-hoc）：浏览器下载后若被拦「无法验证开发者」，右键 pkg →「打开」即可，一次就好；正式签名公证后省去。

<details><summary>其它安装方式（旧通道，0.4.1 起退役出 Release，仓库保留）</summary>

- **手工 DMG**：下载 `ClamAwake.dmg` 拖进「应用程序」，右键 ClamAwake → 打开（首次过 Gatekeeper）；装好的 App 是回退模式——想开关免密，菜单「掌闸服务」→「安装掌闸服务（一次授权，之后开关免密）…」。
- **单命令脚本 `install.sh`**：从本仓库取（Release 不再附带），`sh scripts/install.sh <本地 DMG 路径>`，两拍预告 + 一次管理员授权；行为细节见 [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) §4。

</details>
- **单命令安装/升级（`install.sh`）**：`curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh` 也是两拍——首跑只输出预告（`needs_user_auth=yes` + `prompt_text`，退出码 5，不弹窗不改动）；把 `prompt_text` 转达用户、准备好后 **5 分钟内重跑**同一条命令，才弹这一次管理员授权窗。取消=退出码 4（未安装、未改动）；失败=退出码 1；成功后打印 `readme`。**安装/升级会同时把残留的禁睡闸清为 0**（实际 `SleepDisabled=1` 或旧 state owned → 先 `pmset 0` 并核对）；首跑 `prompt_text` 也会写明这一点与自动恢复条件。**升级后是否自动恢复由 root 自行判定**：只有升级前旧 root state 有效且 `desired=true` 且 `gate_owned=true`（确有活跃的经授权闸持有）才自动恢复保活并清本地 resume 键；否则（旧 0.3.11 首次升级、仅 plugged、残留闸、App 未运行、state 损坏）不自动恢复、删除本地 `resumeKeepAliveOnLaunch` 键，需用户手动开启（菜单点击或 CLI 两拍 + 确认窗）。
- **右键单击菜单栏图标**：直接开启 / 关闭合盖不睡眠（隐藏快捷键，不进菜单；左键仍是打开菜单）；
- **合盖不睡眠范围**：菜单里「开启合盖不睡眠」下面有两个选项，默认**任何情况都不睡**：
  - 服务模式：开关各弹一次 App 内**确认窗**（点「允许」，无需输入管理员密码；点「取消」或 120 秒不点=没改）；在菜单里点开关不弹确认窗、直接生效。
  - 回退模式：开关各弹一次管理员密码窗（闸已在时免弹）。
  - 系统级禁睡随开关生灭，关掉就是真的恢复默认睡眠，合盖必不睡，无论插着电还是用电池；电脑基本不挪窝？选**只在充电时不睡**（零密码，不动系统设置）。
- **`mode` 切档与 `quit` 也进两拍**（CLI）：凡会改闸的 `start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit`，首跑只预告、不弹窗（退出码 5）；转达后 5 分钟内重跑才弹确认窗/密码窗。取消或超时=不改闸：`mode` 整个换档不生效；`quit` 服务模式不退出（回退模式照旧退出，0.3.11 行为）。
- **自动恢复以掌闸服务的 `desired` 为准**：服务模式正常开启后若 App 被杀/崩溃，重启会自动恢复保活与闸（不弹确认窗）；但 **quit 后不自动恢复**（`stop`/自动停止/`mode plugged` 之后同理，需手动再开）——伪造本地 `resumeKeepAliveOnLaunch` 默认值无效。`.resume` 决策带票据（绑定 decision/mode/路径/desired），**真正 hold 前再读一次 `desired`，非 true 不 hold**；`allowPlugged` 后改 `battery` 会被拒并回滚、清 resume 键；回退路径不会转成服务路径无确认 hold；2.5 秒重试每次重新评估 desired/mode。`status` 的 `gate_desired=yes|no|unknown` 用于判读。升级/安装不自动恢复时（见上）本地 resume 键会被清掉，回退模式的一贯本地键行为只在普通重启生效。
- **崩溃/被杀与自动停止**：服务模式下 App 崩溃/被杀由掌闸服务自动撤闸（目标 ≤2 秒），自动停止也自动撤闸、无残留；回退模式保留 0.3.11 边界（自动停止不自动撤闸、无崩溃自愈，残留由菜单「恢复系统睡眠默认」或下次 `stop` 收）。
- 想开机自启：菜单里勾选「登录时启动」；
- **卸载掌闸服务（恢复密码授权）**：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」，或 `sh install.sh --uninstall`（两拍 + 一次管理员授权）；卸载会先恢复默认睡眠并停止 ClamAwake，之后 App 自动回退管理员密码路径。**把 App 拖进废纸篓不会删除 root 服务文件**——卸载 App 前先卸载掌闸服务；漏删时服务无租约、空闲退出、不持有闸（安全），但 `/Library` 文件仍在（急救命令见 [docs/MAINTENANCE.md](docs/MAINTENANCE.md)）。
- 卸载 App：先卸载掌闸服务，退出应用后把 ClamAwake 从「应用程序」拖进废纸篓；若闸仍开着（`sleep_guard=on`），先点菜单「恢复系统睡眠默认」或手动 `sudo pmset -a disablesleep 0`。
- **承诺分级**：「合盖必不睡」由「任何情况都不睡」保证（机制级）；「只在充电时不睡」的行为在 16 寸 MacBook Pro（M 系）上多日实测，不同机型 / 系统版本行为可能不同——遇到合盖仍入睡，请开 issue 反馈（附 `pmset -g log` 最近记录）。
- **已知边界（如实写）**：DMG 仍是 ad-hoc 签名（无 Developer ID、未公证）；**ad-hoc 下管理员授权窗无法以密码学方式绑定安装载荷**，且 in-app 安装/修复/卸载仍会经管理员授权由 root 执行用户可写 App 内的 `gate-service.sh`（已做 root 暂存/复验/内联卸载等纵深防御，但无 Developer ID 下未密码学解决；残余风险见 [SECURITY.md](SECURITY.md)）；掌闸服务把 `pmset -a disablesleep` 当作独占资源，**不要同时用 LidKeep 或手工 `pmset` 改同一开关**；同级用户进程仍可运行/驱动 ClamAwake 本体（改闸命令受两拍 + 确认窗约束，测试钩子只在测试签名副本生效；关闭方向是安全方向）。

> 当前分发物为免签（ad-hoc 签名），首次安装/打开需右键通过一次 Gatekeeper；正式签名公证后省去。安全边界与漏洞报告见 [SECURITY.md](SECURITY.md)；掌闸服务的机制、状态字段与排障见下文「掌闸服务（0.4.0 起）」。

## 自动停止（0.3.11 起）

> 版本注记：v0.4.1 已发版（2026-12-30，Release 资产为 pkg 单通道）。0.3.11 的自动停止规则在 0.4.0 继续有效，收尾边界按服务模式/回退模式分双态（见下）。0.4.0：开关免密（root 掌闸服务）；0.4.1：登录自动恢复遇掌闸服务冷启动改为等待重试（不再弹管理员密码窗）；虚拟屏身份稳定化，ColorSync 不再每次建屏新建 ICC profile。**升级注意：用 pkg 升版会自动重装掌闸服务，无版本回退坑；仅手工 DMG 老用户需注意——升版不重装服务会 pin 版本 mismatch 回退管理员密码窗（设计内回退，不是修复没生效）。**

0.3.11 新增三条自动停止规则：到点或越线后**自动停掉保活**（虚拟屏消失、caffeinate 断言退出），不再需要你盯着。默认开启电量与过热保护，倒计时默认关。

| 规则 | 默认 | 触发条件与范围 |
|---|---|---|
| 电量低时停止 | 开，20% | **仅用电池时**生效；电量百分比 `<=` 阈值即停；阈值 5–95%，菜单预设 10/15/20/25/30/40/50%，自定义走 CLI；百分比向下取整（20.6% 记作 20%）；读不到电量时不触发（此时阈值保护失效） |
| 过热时停止 | 开 | 系统热压力（`ProcessInfo.thermalState`，不是机身温度读数）达到 `serious` 或 `critical` 即停；阈值不可调 |
| 倒计时 | 关 | 1–1440 分钟；保活进入运行态时起算；运行中改时长会按新时长从头计时，改回「关闭」即取消；`countdown 0` 等同于 `off` |

判定顺序固定为 **热压力 → 倒计时 → 电量**，先命中先返回。保活进入运行态后立即评估一次，此后每 5 秒轮询一次，并在电源变化、热状态变化与运行中修改规则时即时评估。

**开启前预检**：`start` 之前会用同一套规则（只看电量与热压力，倒计时不算）检查当前读数；已越线时直接拒开——不建虚拟屏、不弹管理员授权窗（电池档也不会跳过两拍预告），`status` 显示 `phase=stopped` 且 `last_auto_stop=battery|thermal`，日志记 `start-blocked`，菜单顶部显示「上次未开启：…」。被拒时还会清掉此前可能存在的两拍预告标记——条件恢复后下一次 `start` 会重新先出预告（退出码 5），不会直接弹窗。预检拒开不写也不清 `resumeKeepAliveOnLaunch`（原本为 true 的启动恢复意图保留，下次启动条件满足时再试）。接上电源、降温，或关掉对应规则后再开启。**已在开启/启动中时再执行 `start` 是空操作**（不跑预检、不改 `last_auto_stop`）。

**菜单与命令行**：左键菜单 →「自动停止」子菜单可开关电量/过热停止、选停止电量档位、选倒计时（关/15/30/60/120 分钟）；菜单顶部按原因显示「上次自动停止：…」（真自动停止）或「上次未开启：…」（预检拒开），运行中还会显示倒计时剩余。命令行：

```sh
ClamAwake battery-stop on|off|<5-95>   # 电量低时停止（默认 20%，仅用电池时）
ClamAwake thermal-stop on|off          # 过热时停止（默认开）
ClamAwake countdown off|0|<1-1440>     # 倒计时自动停止（分钟；开启/恢复运行时起算）
```

三条命令都不弹窗、不走两拍授权，执行后直接返回最新 `status`。新字段：`battery_stop=20|off`、`thermal_stop=on|off`、`countdown=off|<分钟>`、`countdown_remaining=<剩余秒数>`（仅运行中且有倒计时）、`last_auto_stop=` 或 `battery|thermal|countdown`。事件写入 `~/Library/Logs/ClamAwake/shell.log`（单行 `auto-stop reason=<原因> <key=value 读数>` 或 `start-blocked reason=<原因> <读数>`，带 ISO8601 时间戳，如 `auto-stop reason=battery battery_percent=25 threshold=30`；无 `detail` 字段，每次预检拒开都写一行）；桌面通知是 best-effort，锁屏/勿扰/通知权限受限时可能不显示，以 `status`、菜单与日志为准。

**电池档的边界与承诺分级（重要；0.4.0 起分双态）**：

- **插电档自动停止 = 完整停止**：虚拟屏消失、`caffeinate` 退出、`protecting=no`，零授权、无残留。
- **电池档自动停止 = 看 `gate_service`**：
  - **服务模式（`gate_service=ready`）**：App 会经掌闸服务自动撤闸并清自动恢复授权——`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`、无残留，下次启动不自动恢复（`shell.log` 有 `gate-write path=service action=release source=auto`）；不弹确认窗。release 失败会记 `auto-release-failed` 并重试 1 次，仍失败时菜单显示残留警告，用「恢复系统睡眠默认」或下次 `stop` 收。
  - **回退模式（未安装/不可用/不匹配）**：保留 0.3.11 边界——停掉引擎与断言（`protecting=no`），但 `sleep_guard` 可能仍为 `on`；无人在场时不会弹撤闸授权窗。此时机器仍被 pmset 闸保持唤醒，菜单显示「⚠ 系统级禁睡仍开着（合盖不睡但屏幕会亮着）」与「恢复系统睡眠默认」出口：在场时点它并输入管理员密码即可恢复默认睡眠（或下次手动「关闭合盖不睡眠」/退出时一并撤闸）。
- **因此，电池档的低电量阈值不构成防过放保护**：它只保证停掉虚拟屏与断言，不能保证机器恢复睡眠或电池不再下降；热压力停止同样只卸载虚拟屏负载、不保证降温。

**重启语义**：规则配置（开关、阈值、倒计时时长）持久保存；倒计时截止时间只存内存，使用单调时钟计时，app 重启或 `resumeKeepAliveOnLaunch` 恢复保活时**从进入运行态重新起算**；停止或启动失败会清掉倒计时，改电量/热规则不重置倒计时。`last_auto_stop` 同样是进程内值，重启应用后为空；跨重启查事件看 `shell.log`。

**验证状态（0.4.0，独立复评通过后最终，2026-12-29 15:00 收口）**：独立评审发现 C-1/C-2/I-1..I-5 与 Minor 已修复；**复评（评审记录「复评（修复后）」14:48–15:12）通过：spec ✅ 通过（附发布前条件）/ 质量 approved；新增 Critical 0 / Important 0；上轮问题全关闭；新增 Minor 3 + 测试观察 1 记 ledger（非阻断）**。读数：单元测试 202/202（App 105 + Gate 97）、安装脚本测试 572/572、服务集成 e2e（假引擎）**1016 PASS / 0 FAIL（场景 1–21，新增 20 C-2 / 21 I-1；单实例）**、自动停止回归（假引擎）98/0；**最终构建 15:00**（0.4.0/12/协议 1）：App CDHash `365d0487…`、daemon `1edf5651…`，**DMG 15:00 重建**、`hdiutil verify` VALID、DMG 内 App/daemon == dist（复评独立核对）。C-1 的 symlink/裸路径负例由 `GateEnvironmentTests` + 复评独立隔离实证 + e2e 场景 1 静态断言覆盖（e2e 不跑 symlink 实机负例）。**自动化集成使用假引擎 stub，不启动真实 vd-engine、不建虚拟屏**。**实机验收（2026-12-29 15:21–15:26，用户在场；已本地换装 0.4.0）**：B（`install.sh` 两拍 + 一次管理员授权，从 0.3.11 首次升级 `resume_desired=0`、清残留闸、不自动恢复）、D（AI 两拍 + App 内确认窗**允许**路径 start/stop/start、无管理员密码窗）、G（`kill -9` App **≤0.25s 自动撤闸**、`desired` 保留、清理孤儿后重启自动恢复无确认窗）已实测；**真实 vd-engine 建屏已实机验证（display 5/6/7）**，合盖 L3 仍只能由人确认。**待实机点验**：菜单点击（C，待用户顺手点验）、`mode`/`quit` 真窗（E）、其他命令（F）、自动停止真实场景（H）、真实重启/断电（I）、卸载/回退（J）、手工 DMG 安装（K）、复制/不匹配（L）、卸载后清理（M）、伪造 resume（N）、真窗取消/超时。**已知限制**：SIGKILL App 后子进程 `vd-engine`/`caffeinate` 仍为孤儿（本次手工清理；后续卡）；装机后首次 `status` 曾 `gate_service=unavailable`（冷启动竞态，0.56s 正常）。**未 push、未 tag、未发 Release**（发版待用户决定）；**测试注意：`gate-service-e2e.sh`/`auto-stop-e2e.sh` 不可并发（共享固定 defaults 域/全局 pkill 互踩），须单实例串行；已实现共用单实例锁 `/tmp/clamawake-gate-e2e.lock`（mkdir 原子锁+pid、陈旧锁自动清、trap 释放，并发 ABORT）**。15:00 最终构建单实例全量复跑：e2e 1016/0（场景 1–21）、auto-stop 98/0、swift test 202/202、gate-install-test 572/572；详见 [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md)。

## 掌闸服务（0.4.0 起）：开关免密、自动撤闸与自动恢复

0.4.0 新增一个 root 守护进程 `com.clamawake.gate`（装在 `/Library/PrivilegedHelperTools/`，plist 在 `/Library/LaunchDaemons/`；`RunAtLoad=true`、launchd 按需拉起、空闲退出），由安装时的一次管理员授权装好。目的是：电池档开关与退出不再每次都输管理员密码，并让 App 崩溃/被杀/自动停止时闸能自己撤掉。

- **它做什么**：只接受 ClamAwake 本体（Hardened Runtime + CDHash 锁定）发来的 `hold` / `release` / `state` 三种消息；只写固定参数的 `pmset -a disablesleep 1|0`（没有执行任意命令或传 pmset 参数的入口）。连接即租约：App 进程活着租约就在，连接断（被杀/崩溃）= 租约释放 = 闸自动撤。
- **它不做什么**：不由它启动引擎/虚拟屏/登录项/`vd-engine`；不联网；不读用户文件；不提供任何「任意 root 命令」能力。
- **两拍与确认窗**：会改闸的 CLI 命令（`start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit`）仍走两拍（首跑 exit 5 预告）；第二拍在服务模式弹 App 内确认窗（允许/取消，120 秒超时=取消，点「允许」无需输入管理员密码），回退模式弹管理员密码窗。菜单/右键/自动停止/启动恢复不弹确认窗。
- **取消语义**：开启类回滚（回 `phase=stopped`）；关闭类保持原状；`mode` 整个换档不生效；`quit` 服务模式不退出（回退模式照旧退出）。
- **`status` 新增 5 个只读字段**（旧字段与顺序不变，追加在 `last_auto_stop` 之后）：

| 字段 | 值 | 含义 |
|---|---|---|
| `gate_service` | `ready` / `not_installed` / `unavailable` / `mismatch` | 掌闸服务状态：就绪 / 未安装 / 有 pin 但服务不可达或被拒 / 协议版本不匹配 |
| `gate_lease` | `held` / `none` | 本 App 当前是否持有服务租约 |
| `gate_pending` | `confirm` / `apply` / 空 | `confirm`=确认窗等点击；`apply`=密码窗/RPC/落闸/重连在途；空=空闲 |
| `gate_last_result` | `applied` / `cancelled` / `timeout` / `failed` / 空 | 最近一次闸操作结果（空=本次启动后无闸操作或新操作已开始） |
| `gate_desired` | `yes` / `no` / `unknown` | root state 的自动恢复授权；回退模式恒 `unknown` |

- **`gate_service` 与回退**：`not_installed`（未装/已卸载）→ 回退密码路径，菜单给安装入口；`unavailable`（有 pin 但服务不可达/被拒/被 bootout；或 App 被改内容/Info.plist 未重签导致 SecCode 校验失败、换了构建重签后 CDHash 不匹配）→ 回退密码路径，菜单「修复掌闸服务（重新授权）…」重钉；`mismatch`（协议版本不等）→ 回退密码路径，需重装匹配版本。入口探测对 `unavailable` 会短重试一次（总 ≤ ~1.15 秒），减少 daemon 空闲退出后冷启动的误回退。已持租约后服务失联：App 约 4 秒内重连（仅当 `gate_desired=yes`），失败则回滚保活（停引擎、清 resume、`gate-lease-lost action=rollback`）。**操作入口一旦探测为 ready 后 RPC 失败不回退弹密码窗**，按失败语义处理，下次入口再回退。
- **自动恢复（`desired` 是唯一授权）**：`desired=true` 表示「上次用户显式开启的持有尚未被显式关闭」；只有此时 App 启动或重连才会自动 hold（不弹确认窗）。**`.resume` 在评估时签发绑定 decision/mode/路径/desired 的票据，真正 hold 前再读一次 daemon `state.desired`，非 true 不 hold**；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；回退路径不会转成服务路径无确认 hold；2.5 秒重试每次重新评估（评审 C-2）。`stop`/`quit`/自动停止/`mode plugged`/引擎收尾会把它置 false——**服务模式下 quit 后不自动恢复**，需手动再开。本地 `resumeKeepAliveOnLaunch` 只是提示：`desired=false` 时伪造 `defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true` 不启动、不 hold、不弹确认窗，App 会清本地键并记 `resume-denied reason=desired-false`；`gate_desired` 读不到时 fail-closed（不自动启动，记 `resume-deferred reason=desired-unknown`）。**升级/安装由 root 自行读取旧 root state 与实际 `pmset` 决定**：仅当旧 state 有效且 `desired=true` 且 `gate_owned=true` 才 `resume_desired=1`（自动恢复 battery 保活）；旧 0.3.11 首次升级、plugged 保活、残留闸、App 未运行、state 损坏 → `resume_desired=0`，`install.sh` 删除本地 resume 键、不自动拉起保活，需手动开启（评审 I-2）。
- **崩溃与断电自愈（仅服务模式）**：App 被杀/崩溃 → 内核断连 → 服务撤闸（目标 ≤2 秒；`gate.log` 有 `disconnect-release … desired=kept`），`desired` 保留，重启 App 自动恢复；服务 daemon 被杀/崩溃 → launchd 重启并启动对账（闸置 0、`desired` 保留）→ App 重连 hold；App 与服务同时死/断电/强制重启 → 下次服务启动（开机 `RunAtLoad`）先对账撤闸。**回退模式没有这些自愈**。
- **卸载/回退**：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」或 `sh install.sh --uninstall`（两拍 + 一次管理员授权）会清除 `/Library/LaunchDaemons/com.clamawake.gate.plist`、`/Library/PrivilegedHelperTools/com.clamawake.gate`、`/Library/Application Support/ClamAwakeGate/`（pin/state）、`/Library/Logs/ClamAwakeGate/`，并把闸恢复为 0；之后 App 立刻回退管理员密码路径。手工急救命令见 [docs/MAINTENANCE.md](docs/MAINTENANCE.md)。
- **排障入口**：App 日志 `~/Library/Logs/ClamAwake/shell.log`（`gate-*`/`resume-*` 行）；服务日志 `/Library/Logs/ClamAwakeGate/gate.log` 与 `stdio.log`；`launchctl print system/com.clamawake.gate`；state `/Library/Application Support/ClamAwakeGate/state.plist`（`desired`/`gate_owned`）。常见问题（unavailable/mismatch/残留/重钉/自动恢复不生效）见 [docs/MAINTENANCE.md](docs/MAINTENANCE.md)。
- **测试环境变量**：全部 `CLAMAWAKE_TEST_*`（含 `CLAMAWAKE_TEST_ENGINE_PATH`/`CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` 假引擎等 12 个变量）仅在**测试签名副本**生效：`CLAMAWAKE_TEST_PORT` 已设、`Bundle.main.bundleIdentifier` 非 nil 且 ≠ `com.clamawake.app`、**本进程代码签名 identifier == bundle id 且 ≠ 生产 id**（评审 C-1 起不再只靠 bundle id 字符串——symlink/裸路径/改 Info.plist 不重签都不生效）。**不要在生产安装环境设置它们**。
- **独占 pmset**：掌闸服务把 `pmset -a disablesleep` 当作独占资源——hold 会把闸置 1（即使别处已置 1 也接管所有权），release 归零时会把闸置 0（即使原本是别处设的）。**不要同时用 LidKeep 或手工 pmset 改写同一开关**。

**到这里，你的安装和使用就全部完成了。**后面的章节是写给命令行用户和想了解实现原理的读者的——使用菜单栏应用的你，不需要阅读它们。

## 命令行用户（geek / AI 工程）

菜单栏应用之外，仓库提供两个命令行工具与完整构建链（命令行文本里的 `battery` / `plugged` 是两个选项的内部值：`battery`=任何情况都不睡、`plugged`=只在充电时不睡）：

- `vd-engine` — 虚拟屏引擎（创建 / 查询虚拟屏，含 `doctor` 环境自检）
- `mirror-probe` — 显示器镜像工具（虚拟屏与内屏建立 / 解除镜像）
- 菜单栏壳源码在 `shell/`；`scripts/make-dmg.sh` 一条命令产出 `dist/ClamAwake.dmg`

### 应用自带的命令行（v0.3.4+）

菜单栏应用本身也能被命令行驱动：命令发给正在运行的 app，走的是与菜单、右键完全相同的那条路径，开关状态与图标同步，不会出现两套机制。

```sh
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # phase / display_id / protecting / login / sleep_guard / mode / power / battery_stop / thermal_stop / countdown / countdown_remaining / last_auto_stop / gate_service / gate_lease / gate_pending / gate_last_result / gate_desired
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake start --wait # 开合盖不睡眠，等到建屏完成或失败
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake stop
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake toggle      # 同右键
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake login on|off
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake mode plugged|battery   # battery=任何情况都不睡（改闸时两拍：服务模式确认窗点允许免密，回退模式管理员密码窗）；plugged=只在充电时不睡
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake battery-stop on|off|<5-95>   # 电量低时自动停止（默认 20%，仅用电池时）
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake thermal-stop on|off          # 过热时自动停止（默认开，热压力 serious 及以上）
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake countdown off|0|<1-1440>     # 倒计时自动停止（分钟；默认关，运行时起算）
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake quit        # 退出应用（服务模式有闸时两拍 + 确认窗；取消/超时不退出）
```

app 没在运行时，除 `quit` 外的命令会先用 `open -b com.clamawake.app` 拉起它再执行；输出是 `key=value` 行，可直接给脚本消费。**0.4.0 起**：会改闸的 `start`/`stop`/`toggle`/`mode`/`quit` 都走两拍（首跑 exit 5 预告，第二拍才弹窗）；服务模式弹 App 内确认窗（点允许免密），回退模式弹管理员密码窗；`status` 追加 `gate_service`/`gate_lease`/`gate_pending`/`gate_last_result`/`gate_desired` 五行（语义见上文「掌闸服务」节）。

### 快速上手（命令行）

前提：macOS + [Xcode Command Line Tools](https://developer.apple.com/xcode/features/)（提供 swiftc；没装的话 `xcode-select --install`）。

### 第 1 步：构建

```sh
swiftc -O src/vd-engine.swift -o vd-engine
swiftc -O src/mirror-probe.swift -o mirror-probe
```

两条命令都无输出即构建成功——目录里多出 `vd-engine`、`mirror-probe` 两个可执行文件。

### 第 2 步：环境自检

```sh
./vd-engine doctor
```

stdout 每行一项检查（`check=… result=…`），建议和警告走 stderr。五项全部 pass、退出码 0，环境就绪：

```text
check=private_class result=pass detail=CGVirtualDisplay available
check=caffeinate result=pass detail=/usr/bin/caffeinate present
check=displays result=pass detail=2 display(s) online, 1 builtin
check=keepalive_running result=pass detail=no vd-engine pid; no kya display; no caffeinate assertion
check=lid_sleep result=pass detail=SleepDisabled=1 (lid-close sleep disabled)
```

重点看两行（warn 不阻塞，但要看 stderr 里的建议）：

- `lid_sleep` 为 warn → 合盖会入睡，照 stderr 里的确切命令禁睡：`sudo pmset -a disablesleep 1`（恢复默认 `sudo pmset -a disablesleep 0`）；
- `keepalive_running` 为 warn → 已有一套合盖不睡眠在跑（引擎进程 / kya 标记屏 / caffeinate 断言），照 stderr 处理：复用它，或 `kill -TERM <pid>` 结束后再继续。

### 第 3 步：启动引擎（前台，别关这个终端）

```sh
./vd-engine create 1800 1169 --hold
```

发生了什么：一块 1800×1169（像素同 1800×1169，非 HiDPI）的虚拟屏挂进系统；stdout 打印它的屏 id（如 `22`），stderr 打印诊断；随后进程停在前台持有这块屏——**Ctrl-C 或关掉终端，屏就没了**。

（1800 1169 是常见 MacBook 内屏的逻辑分辨率。不传 `--hidpi`：合盖后这块画布是整机唯一显示器，WindowServer 合成量随像素数走，非 HiDPI 让合盖态负载降到 HiDPI 的 1/4——保活没人看画面，不需要 HiDPI。想省事可换 `1920 1080`。）

### 第 4 步：合盖

另开一个终端：

```sh
caffeinate -d &
```

然后合盖：屏幕熄灭，机器继续跑，视觉采集拿到的是虚拟屏画面而不是黑屏。

（`lid_sleep` 未禁睡、又没有「外接屏 + 电源」的 clamshell 条件时，合盖会直接入睡——这就是第 2 步要处理的事。）

### （可选）把虚拟屏镜像到内屏

视觉采集要拿到「和当前会话一致的画面」时用：

```sh
./mirror-probe mirror 1 22     # 1=内屏 id（vd-engine list 里 main=yes），22=虚拟屏 id
# stdout: mirrored
./mirror-probe status 22       # 读回验证：打印 1（内屏 id），无镜像时打印 0
./mirror-probe unmirror 22     # 解除：stdout: unmirrored
```

### 解除合盖不睡眠

- 结束引擎：回引擎那个终端按 Ctrl-C（或另开终端 `kill -TERM <引擎pid>`）——虚拟屏随进程消失，会话级镜像关系随之自然失效；
- 想立刻点亮内屏：`caffeinate -u -t 3`。

## 使用

不带参数运行 `vd-engine` 或 `mirror-probe` 会打印 usage；以下说明与之一致，以程序输出为准。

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

`remove` 是有意「不静默失败」的：跨进程没有销毁 API，它面对的必然是别的进程持有的屏，程序会把真正可行的销毁办法讲清楚。

`list` 输出里 `kya=yes` 的屏是本引擎创建的虚拟屏（vendor 标记），`main=yes` 的是系统主屏（通常即内屏）。

### mirror-probe

```text
用法:
  mirror-probe mirror   <internalID> <virtualID>
  mirror-probe unmirror <virtualID>
  mirror-probe status   <displayID>
```

方向约定：`mirror` 让虚拟屏（virtualID/slave）镜像内屏（internalID/master）；`unmirror` 解除 virtualID 的镜像关系；`status` 打印 CGDisplayMirrorsDisplay 读数（只读无副作用）。

### 合盖不睡眠配方

```sh
vd-engine create 1800 1169 --hold &
caffeinate -d &
```

之后合盖：屏幕熄灭，机器继续运行，视觉采集不受影响。解除时结束引擎进程（Ctrl-C 或 `kill`），再跑 `caffeinate -u -t 3` 唤醒显示器。

画布刻意不传 `--hidpi`（像素 1800×1169，不是 3600×2338）：合盖后它是整机唯一显示器，WindowServer 合成量随像素数走，非 HiDPI 把合盖态负载降到 HiDPI 的 1/4，逻辑布局不变。应用内置档位同此（0.3.9 起）。

### 在 DeepSeek Harness 里用（插件形态）

DSH 插件已独立成仓：[zhangweijian97/dsh-clamawake](https://github.com/zhangweijian97/dsh-clamawake)。它把本应用的引擎绑到 DSH 宿主生命周期上：宿主起来＝合盖不睡眠配方在跑，宿主停止＝收掉自有子进程；已有 `kya=yes` 屏时复用不重建；引擎意外退出自动重启（退避 1s→30s）。

引擎随本应用提供，插件仓只放代码——所以先装 ClamAwake，再装插件。装载方式与细节见插件仓 README。

## For AI agents

面向自动化调用的精确契约。两条约定贯穿始终：**stdout 只放机器可读结果**（屏 id / `mirrored` / `unmirrored` / 读数 / doctor 的 `check=` 行）；**诊断与可执行恢复动作走 stderr**。分支判断依据 = 退出码 + stdout，不要解析 stderr 文案（stderr 目前是中文诊断，人读的）。

智能体说明书（动手前先读，运行时课的本体）：`ClamAwake readme`——装机后即可取；本节（README 文件）是路标。

### 安装（agent 可直接执行，需一次管理员授权）

普通用户装的那份 `.app`，你也可以装——但 0.4.0 起安装会**弹一次管理员密码窗**（装 root 掌闸服务 `com.clamawake.gate`）；之后电池档开关与退出只需在 App 内确认窗点「允许」（无需输入管理员密码）。不能代输密码、也不能绕过授权：

```sh
# 单命令安装（首选；两拍：首跑只预告、exit 5，不弹窗不改动）：
curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh
# 首跑输出 needs_user_auth=yes + prompt_text=…、退出码 5：
#   把 prompt_text 原话转达用户，等他说准备好，5 分钟内重跑同一条命令才弹这一次管理员授权窗。
#   取消=退出码 4（未安装、未改动）；失败=退出码 1；成功=装好/换装并恢复保活、打印 readme。

# DMG 手动安装（备选，单命令不可用时）：
# 已经装过就跳过，别覆盖正在运行的应用
test -d /Applications/ClamAwake.app && echo installed

curl -L -o /tmp/ClamAwake.dmg https://github.com/zhangweijian97/ClamAwake/releases/latest/download/ClamAwake.dmg
hdiutil attach /tmp/ClamAwake.dmg -nobrowse -readonly
cp -R "/Volumes/ClamAwake/ClamAwake.app" /Applications/
hdiutil detach "/Volumes/ClamAwake"

/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status   # 顺带把应用拉起来并打印状态
```

- **已装旧版（如 0.3.11）要升级 / 开关免密** → 仍运行 `install.sh`（它换装并装掌闸服务，同样只需一次授权）；已装 0.4.0 且服务 ready 才可跳过。只 `cp -R` App 不装服务只会得到回退模式。
- **手工 DMG 用户**：拖进 `/Applications` 后只是回退模式（电池档仍走管理员密码）。想开关免密，让用户点菜单栏菜单「掌闸服务」→「安装掌闸服务（一次授权，之后开关免密）…」，弹一次管理员授权窗；装好后 `status` 的 `gate_service=ready`，之后开关免密（确认窗）。卸载走菜单「卸载掌闸服务（恢复密码授权）…」或 `sh install.sh --uninstall`。
- `/Applications` 对管理员账号可写（`drwxrwxr-x root:admin`），不需要 sudo；**但装掌闸服务需要一次管理员授权**（`install.sh` 两拍 / 菜单安装）。
- 这条路径依赖「curl 下载的产物不带隔离标记」。若目标机器仍弹「未验证的开发者」，让用户手动右键打开一次即可——**不要用 `xattr -d com.apple.quarantine` 去清标记**；
- 版本对账：`/Applications/ClamAwake.app/Contents/Resources/vd-engine version`（0.4.0）；`status` 的 `gate_service`（`not_installed`/`ready`/`unavailable`/`mismatch`）；
- 下文出现的 `ClamAwake` 指 `/Applications/ClamAwake.app/Contents/MacOS/ClamAwake`，`vd-engine` 指 `/Applications/ClamAwake.app/Contents/Resources/vd-engine`；
- 如果你的运行环境支持 skill，仓库里的 `skills/clamawake/SKILL.md` 是同一套操作的技能形态；`ClamAwake readme`、SKILL 与本节三面同向维护。

### 决策表（用户意图 → 动作）

| 用户说的 | 你做的 |
|---|---|
| 合盖继续跑 / 别让电脑睡 | 先按原话与 `status` 的 `power` 选档（见下），`start --wait`，再轮询 `status` 确认 `protecting=yes`（服务模式另看 `gate_lease=held`、`gate_pending=` 空、`gate_last_result=applied`） |
| 跑完这个任务就关 | 同上；收尾由你负责（见「收尾」）。默认已有电量/过热自动停止；想让它到点自己停，可在 `start` 前设 `countdown`（15/30/60 或 1–1440 分钟，默认不限时） |
| 想限时跑 / 到点自动停 | `ClamAwake countdown 15`（或 30/60/1–1440 分钟；运行中改值从头计时）再 `start --wait`；`countdown off` 取消 |
| 电池/过热自动停太吵或要关 | `battery-stop off` / `thermal-stop off`；重新打开用 `on` 或直接给阈值 `battery-stop 25` |
| 不用了 / 想省电 | `ClamAwake stop`（CLI 两拍；服务模式确认窗点允许=关干净；取消=关闭未发生） |
| 为什么合盖还是睡了 | `vd-engine doctor` 看 `lid_sleep`，再读 `status` 的 `mode`、`power` 与 `gate_*` |
| 开机自启 | `ClamAwake login on` |
| 看服务状态 / 修复 / 卸载 | `status` 的 `gate_service`；异常走菜单「掌闸服务」→「修复掌闸服务（重新授权）…」；卸载走菜单或 `install.sh --uninstall` |

`mode` 两个值按「覆盖范围」起名，按字面猜会错：

| 值 | 真实语义 | 授权 |
|---|---|---|
| `mode battery`（默认） | **任何情况都不睡**（用电池也保） | 改闸时两拍 + App 确认窗（点「允许」，无需输入管理员密码）；闸已在（已持租约）则免弹；回退模式为两拍 + 系统管理员密码窗（你不能代输密码） |
| `mode plugged` | **只在充电时不睡**（电池上合盖会睡） | 零授权；从 battery 切换且持租约/闸在 → 两拍 + 确认窗（回退模式两拍 + 密码窗） |

选档规则：用户在电池上也要合盖不睡 → `battery`，把授权/确认那一步交回用户；只是插电跑任务 → `plugged`。**顺序重要**：`start` 用当前档位——先 `mode` 好再 `start --wait`。

电池档开启/关闭会弹窗：服务模式弹 App 内**确认窗**（允许=保活生效/闸生效，`status` 读 `protecting=yes` 且 `sleep_guard=on`；取消或 120 秒不点=开启回滚到 `phase=stopped`）；回退模式弹系统管理员密码窗（允许=生效；不允许=回滚，想开再 `start` 一次）。**`mode` 切换与 `quit` 凡会改闸也进两拍**（0.3.11 的「mode/quit 不进两拍」已作废）：取消/超时=`mode` 整个换档不生效、`quit` 服务模式不退出（回退模式 quit 取消仍照退，0.3.11 旧行为）。

**自动停止（默认开，不弹窗、不进两拍）**：电池档用电池时电量 `<=` 阈值（默认 20%，可配 5–95）、或热压力到 `serious` 及以上（`thermal-stop off` 可关）会自动停掉保活；倒计时默认关，`countdown 15|30|60|<分钟>` 可设 1–1440 分钟（`countdown off` 或 `countdown 0` 取消）。读 `status` 的 `battery_stop` / `thermal_stop` / `countdown` / `last_auto_stop`，自动停止后 `last_auto_stop=battery|thermal|countdown`、`protecting=no`，事件在 `~/Library/Logs/ClamAwake/shell.log`（`auto-stop reason=… <读数>` 行）。**运行中/启动中再执行 `start` 是纯空操作**（不跑预检、不清 `last_auto_stop`、不发通知、不写日志）。开启前会用同一策略预检：已越线时 `start` 被拒开（`phase=stopped`、`last_auto_stop=battery|thermal`、日志 `start-blocked reason=… <读数>`），不建屏、不弹授权、也不出两拍预告；被拒会清掉旧的两拍预告标记，条件恢复后下一次 `start` 必须重新从 `exit 5` 预告开始；预检拒开不写也不清 `resumeKeepAliveOnLaunch`（若原为 true 则保留，下次启动条件满足时再尝试恢复；服务模式还须 `desired=true`）。**`last_auto_stop` 同时承载自动停止与预检拒开两种原因**——菜单分别显示「上次自动停止：…」/「上次未开启：…」，日志分别看 `auto-stop` / `start-blocked` 行。**自动停止的收尾分双态**：服务模式（`gate_service=ready`）自动撤闸并清自动恢复授权——`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`、无残留（`shell.log` 有 `gate-write path=service action=release source=auto`）；回退模式（未安装/不可用/不匹配）保留 0.3.11 边界——**电池档自动停止不自动撤系统级禁睡**，`sleep_guard=on` 残留时机器仍不睡，这不是干净收尾，请用户在场点菜单栏「恢复系统睡眠默认」并输密码（或再走一次 `stop` 授权）。低电量阈值在电池档不构成防过放保护。通知是 best-effort，不作判读依据。`last_auto_stop` 是进程内值，重启即空，跨重启看日志。

### 授权两拍（退出码 5）

会弹窗/确认窗的命令——`start` / `stop` / `toggle` / `mode battery` / `mode plugged` / `quit` 中凡会改闸的——都走两拍：

1. 首跑**不执行、不弹窗**：stdout 输出 `needs_user_auth=yes` 与 `prompt_text=…`，退出码 **5**；
2. 把 `prompt_text` 里的原话转达用户，等他说准备好，再重跑同一条命令（5 分钟内有效）——第二拍才真正执行并弹窗。

`prompt_text` 写明窗口类型：服务模式含「确认窗」「无需输入管理员密码」（App 内确认窗，点允许免密）；回退模式含「管理员授权窗」「输密码」（系统密码窗）。跳过转达直接重跑=预告失效，用户会被突然的弹窗打断；超过 5 分钟重跑重新走第一拍。闸已是目标值（免弹路径）不进两拍，直接执行。`install.sh`（安装/卸载）也走同一协议预告（同样退出码 5）。非闸命令（`status`、`login`、`battery-stop`、`thermal-stop`、`countdown`、`readme`、`help`）永不进两拍；菜单/右键/自动停止/退出收尾不弹确认窗。

**第二拍立即返回状态快照**：不要报「已生效」——轮询 `status`（0.5–1s 间隔，最多约 150s 覆盖 120 秒确认窗超时）直到 `gate_pending=` 为空且 `gate_last_result` 落定（`quit` 则等进程消失/控制端口不可达）。`gate_pending=confirm`=确认窗等点击；`gate_pending=apply`=密码窗/RPC/落闸/重连在途；飞行中不要抢读终态。

**取消/超时 = 不改闸**（`gate_last_result=cancelled|timeout`）：开启类回滚（`phase=stopped`、`resumeKeepAliveOnLaunch=false`）；关闭类保持原状（运行中 `protecting=yes`、`sleep_guard=on`、`gate_lease=held`）；`mode` 整个换档不生效；`quit` 服务模式不退出、保活与闸不变（回退模式 quit 取消仍照退）。

`ClamAwake readme` ——输出智能体说明书（动手前先读；三时刻最小集+禁言单+验收，运行时面）。

### 服务模式、确认窗、自动恢复与卸载（0.4.0）

- **两条路径**：`status` 的 `gate_service` 为 `ready` → 服务路径（App 确认窗）；`not_installed`/`unavailable`/`mismatch` → 回退 osascript 管理员密码路径（0.3.11 行为）。`unavailable` 常见于 pin 与当前 App 的 CDHash 不匹配（手工只拷 App/换了构建/服务被 bootout）；`mismatch` 为协议版本不等。入口探测为 ready 后 RPC 失败**不回退弹密码窗**，按失败处理、下次入口再回退；已持租约后服务失联 → App 约 4 秒内重连（仅 `gate_desired=yes`），失败回滚保活并记 `gate-lease-lost action=rollback`。
- **新 status 字段（只读，追加在 `last_auto_stop` 之后）**：`gate_service=ready|not_installed|unavailable|mismatch`、`gate_lease=held|none`、`gate_pending=confirm|apply|空`、`gate_last_result=applied|cancelled|timeout|failed|空`、`gate_desired=yes|no|unknown`。
- **自动恢复以 root `desired` 为准**：服务模式下本地 `resumeKeepAliveOnLaunch` 只是提示——**伪造 resume 无效**（`desired=false` 时 `defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true` 不启动、不 hold、不弹确认窗，App 清本地键并记 `resume-denied reason=desired-false`）；**服务模式 quit 后不自动恢复**（`stop`/自动停止/`mode plugged` 后同理；重启需手动 `start` 两拍）。崩溃/被杀后若上次显式开启且未显式关闭（`desired=true`）→ 重启 App 自动恢复保活与闸（不弹确认窗）。**`.resume` 自带票据（绑定 decision/mode/路径/desired），hold 前再读一次 `state.desired`，非 true 不 hold**；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；回退路径不转服务路径无确认 hold；2.5s 重试每次重新评估（C-2）。`gate_desired` 读不到 → fail-closed（`resume-deferred reason=desired-unknown`，不自动启动）。**升级/安装**：root 只认旧 root state（`desired=true` 且 `gate_owned=true` 且 state 有效）才接续自动恢复；旧 0.3.11 首次升级、plugged、残留闸、App 未运行 → `resume_desired=0`，删除本地 resume 键、不自动恢复，需手动 `start`（两拍）或菜单开启（I-2）。回退模式沿用本地键旧行为（升级后本地键被删，同样不自动恢复）。
- **自动停止/崩溃双态**：服务模式自动停止自动撤闸并清 desired（`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`、无残留）；App 崩溃/被杀 → 断连自动撤闸（目标 ≤2s）、desired 保留；daemon 崩溃 → launchd 重启对账，App 重连 hold。回退模式保留 0.3.11 边界（自动停止不自动撤闸、无崩溃自愈、残留由菜单出口/下次 stop 收）。
- **卸载/回退**：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」，或 `sh install.sh --uninstall`（两拍 + 一次管理员授权）；卸载后 `gate_service=not_installed`，改闸自动回退管理员密码路径；卸载清理 `/Library` 服务文件与日志、`state` 删除即 desired 消失。先卸载服务，再删 App（拖废纸篓不删 root 文件）。服务异常时菜单给「修复掌闸服务（重新授权）…」（重钉=一次管理员授权）。
- **测试环境变量门禁**：全部 `CLAMAWAKE_TEST_*` 仅在**测试签名副本**生效——`CLAMAWAKE_TEST_PORT` 已设、`Bundle.main.bundleIdentifier` 非 nil 且 ≠ `com.clamawake.app`、**本进程代码签名 identifier == bundle id 且 ≠ 生产 id**（四条件同时成立；symlink/裸路径启动真构建、改 Info.plist 不重签都不生效；评审 C-1）。生产安装环境**不要设置**。

### 退出码语义（以源码与实测为准）

`vd-engine`：

| 退出码 | 语义 | 触发场景 |
|--------|------|----------|
| 0 | 成功 | `create` / `list` / `hi` / `doctor` 正常完成（doctor 有 warn 仍为 0） |
| 1 | 运行错 | 建屏失败（私有类缺失 / 构造失败 / `applySettings:` 被拒 / 3s 未上线）；`remove` / `hi` 目标屏不在线；`list` 在线列表为空；doctor 发现阻塞问题（fail） |
| 2 | 用法错 | 无参数、未知子命令、参数解析失败（W/H 非正整数、id 非法、分辨率超 8192/16384 上限、doctor 带多余参数） |

`mirror-probe`：

| 退出码 | 语义 | 触发场景 |
|--------|------|----------|
| 0 | 成功 | `mirror` / `unmirror` 生效（读回验证通过，stdout 为 `mirrored` / `unmirrored`）；`status` 打印镜像目标 id |
| 1 | 运行错 | 任一 id 不在线；显示配置 API 失败；`mirror` / `unmirror` 读回验证 1s 未生效 |
| 2 | 用法错 | 无参数、未知子命令、id 非法（非数字 / 0 / 内屏与虚拟屏同 id） |

注意：`vd-engine remove` 对任何在线屏都退出 1——这是设计而非故障（跨进程无销毁 API，stderr 讲清真正可行的销毁路径）。

### 第 0 步：环境自检

```sh
vd-engine doctor    # 退出码 0=无阻塞问题（warn 可继续） / 1=有阻塞问题 / 2=用法错
```

stdout 逐行 `check=<key> result=<pass|warn|fail> detail=<…>`，按 result 路由：

- 全 pass → 继续；
- `keepalive_running` warn → 引擎 pid / kya 屏 id / caffeinate 断言都在 detail 里；不是你有意保留的就 `kill -TERM <pid>`；
- `lid_sleep` warn → 照 stderr 的确切命令禁睡（`sudo pmset -a disablesleep 1`）；
- 任一 fail → stderr 有说明，中止流程。

### 合盖不睡眠会话标准序列（每步预期输出已实测）

```sh
# 1) 建屏并常驻持有。stdout 打印屏 id（已 fflush，重定向到文件可即时读到）；stderr 打印诊断。
vd-engine create 1800 1169 --hold >"$TMP/vd-id" 2>"$TMP/vd-err" &
for i in $(seq 1 30); do [ -s "$TMP/vd-id" ] && break; sleep 0.2; done
VIRTUAL_ID=$(cat "$TMP/vd-id")    # 例：22；等待循环兜 WindowServer 挂屏的最多 3s
ENGINE_PID=$!
```

```sh
# 2) 查看在线情况（只读，退出码 0）。kya=yes 的行是 ClamAwake 虚拟屏；main=yes 的是内屏。
vd-engine list
# stdout 首行：# 在线显示器 N 个（main=系统主屏）
# 随后每屏一行：id=<n> main=<yes|no> builtin=<yes|no> active=<yes|no> asleep=<yes|no> mirror_of=<id|none> points=<WxH> pixels=<WxH> hidpi=<yes|no> vendor=… product=… serial=… kya=<yes|no>
```

```sh
# 3)（可选，视觉采集用）虚拟屏镜像内屏：<internalID> = list 里 main=yes 的 id
mirror-probe mirror "$INTERNAL_ID" "$VIRTUAL_ID"
# 退出码 0，stdout 恰好一行：mirrored

# 4) 读回验证（只读无副作用）
mirror-probe status "$VIRTUAL_ID"
# 退出码 0，stdout 为镜像目标 id（已镜像=内屏 id，如 1；未镜像=0）

# 5) 解除镜像
mirror-probe unmirror "$VIRTUAL_ID"
# 退出码 0，stdout 恰好一行：unmirrored
```

```sh
# 6) 收尾：结束引擎，虚拟屏随进程消失，会话级镜像关系自然失效（无需先 unmirror）。
kill -TERM "$ENGINE_PID"
# 验证收屏：vd-engine list 不再有 $VIRTUAL_ID 的行
```

### 验证阶梯（你能向用户声称什么）

- **L1 组件**：`vd-engine doctor` 五项 pass——只说明环境可用；
- **L2 应用**：`status` 里 `phase=running` 且 `protecting=yes`——只说明保活在跑；
- **L3 结果**：合盖后机器没睡——**只有人合上盖子才能确认，不要代替用户宣布**。报告时给「组件已就绪，合盖效果请合上确认」。

### 收尾（不要留残留）

- 你开的保活由你关：任务结束或用户说「可以了」→ `stop`（或 `quit`）；跑完（被自动停掉）也检查终态；
- 收尾判据：`status` 的 `protecting=no` **且** `sleep_guard=off`，且 `vd-engine list` 里没有 `kya=yes` 的屏；**服务模式**另确认 `gate_lease=none`、`gate_pending=` 空、`gate_last_result=applied`（`gate_desired=no` 表示已清自动恢复授权）；
- 保活在运行中手动 `stop`（电池档）：服务模式弹确认窗——点「允许」=关干净（`protecting=no`、`sleep_guard=off`、`gate_lease=none`），点取消/120 秒超时=关闭没有发生、保活继续（`protecting=yes`），想关再 `stop` 一次（重新两拍）；回退模式输密码=关干净，不允许=关闭没有发生；
- 若任务期间发生自动停止（`protecting=no` 且 `last_auto_stop=battery|thermal|countdown`）：**服务模式已自动收干净**（`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`；若 `sleep_guard=on` 说明 release 失败/对账待收，用菜单「恢复系统睡眠默认」或再 `stop`）；**回退模式**插电档已完整收尾，电池档要再读 `sleep_guard`——仍为 `on` 时不算干净，提醒用户点菜单「恢复系统睡眠默认」并输密码（或再 `stop` 一次走授权），直到 `sleep_guard=off`；残留态再 `stop` 只是撤闸，点不允许=闸仍在、保活仍是停的（不要报成「保活还在跑」）；
- 退出应用用 `ClamAwake quit`：服务模式有闸时两拍 + 确认窗——允许=撤闸后退出（desired 置 false，下次启动不自动恢复）；取消/超时=**不退出**、保活与闸不变；无闸可退时直接 `bye` 并清 desired。回退模式沿用旧行为（撤闸取消也照退，残留留给菜单出口）；
- 不要 `kill` 别的 vd-engine 进程——那可能是菜单栏应用或另一个工具建的屏。

### 错误处理约定

- `start` 被预检拦下不是故障：`phase=stopped`、`last_auto_stop=battery|thermal`，`status` 退出码仍为 0；被拒会清两拍预告标记，条件恢复后重新 `start` 会先返回 `exit 5` 预告；照「接电/降温/关规则后再开」处理，不要反复重试 `start`。
- 参数越界（`battery-stop` 不在 5–95、`countdown` 不在 1–1440 等）CLI 以退出码 2 拒绝；退出码 5 是授权预告，不是失败。
- 退出码 5 后必须转达 `prompt_text` 并等用户准备好再重跑；第二拍 exit 0 只是受理/快照，按「授权两拍」轮询终态。用户取消/超时：`gate_last_result=cancelled|timeout`——开启类回滚、关闭类/`mode` 保持原状、服务模式 `quit` 不退出；报「用户取消/未操作，未改动」，不要报已生效。
- 服务模式 hold/release 失败不回退弹密码窗：开启失败回滚保活、关闭失败保持原状、自动停止失败记 `auto-release-failed` 并重试 1 次、仍失败菜单显示残留警告（「恢复系统睡眠默认」或下次 stop 收）；下次操作入口探测到不可用会自动回退。`gate_last_result=failed` 时读 `error` 行与 `~/Library/Logs/ClamAwake/shell.log`（`gate-write`/`gate-lease-lost`/`auto-release-failed`）。
- 服务失联回滚：`protecting=no`、`gate_lease=none`、`gate_last_result=failed`、`resumeKeepAliveOnLaunch=false`、`shell.log` 有 `gate-lease-lost action=rollback`；修好服务（菜单「修复掌闸服务（重新授权）…」）后重新 `start`（两拍）。
- 服务不可用/不匹配：`gate_service=unavailable|mismatch` 时自动回退管理员密码路径，不持租约；`not_installed` 时菜单给安装入口；已持租约后失联按上一条回滚。
- 确认窗在 App 后台没看到：提示用户看屏幕/菜单栏；不要反复重跑第二拍（标记已消费，会重新首拍）；`gate_pending=confirm` 可观测，超时后 `gate_last_result=timeout`。
- 自动恢复没发生：看 `gate_desired`（`no`=上次已显式关闭/quit/自动停止/mode plugged，设计不自动恢复；`unknown`=desired 读不到，`resume-deferred` fail-closed）；本地 resume 键只是提示，伪造无效（`resume-denied`）。

任何非 0 退出码，stderr 都带原因，多数场景带可执行恢复动作（例：`remove` 的完整销毁路径说明；`status` 对离线 id 的「读数不可信」提示；`mirror` 指明哪个 id 不在线）。恢复动作照跑即可；stdout 的 `check=` / `id=` / 读数行才是程序化分支的依据。

## 原理

想了解实现机制的读者看这里。

核心是 macOS 的私有 `CGVirtualDisplay` 类族。这些类没有公开头文件，ClamAwake 用 `NSClassFromString` 取类、`objc_msgSend` 做消息派发，按每个方法的真实 ABI 强转函数指针来调用（Swift 无法给运行时注册的私有 ObjC 类写 extension）。私有类族没有 destroy API——虚拟屏的生命周期等于创建它的进程的生命周期，引擎用 `--hold` 前台常驻来持有屏幕。

合盖侧配合 `caffeinate -d` 显示断言（完整配方见上文）。另外，若你的机型合盖后仍会入睡，需要系统级禁睡：`pmset` 的 `SleepDisabled` 项。应用形态下由 ClamAwake 代为设置：安装掌闸服务后经 root 服务写入（电池档开关/退出走确认窗），未安装或服务异常时回退系统管理员授权窗；纯命令行 `vd-engine` 配方仍需自己 `sudo`。`vd-engine doctor` 会读这一项，未禁睡时给出确切命令（见[快速上手](#快速上手命令行)）。

## 故障排查

### 合盖后机器还是睡了？

你选了「只在充电时不睡」而此刻正用电池——切到「任何情况都不睡」（只在充电时不睡的选项在用电池时挡不住合盖睡眠，这是 macOS 的电源策略：合盖唤醒模式需要接电源）。

### 引擎启动失败（create 退出 1）

stderr 会写明具体原因，常见三种：

- 「私有类 CGVirtualDisplay 不存在」——本机 macOS 没有这个私有类，ClamAwake 无法工作。跑 `vd-engine doctor`，`private_class` 为 fail 即确认；无恢复动作（取决于系统版本）。
- 「applySettings: 返回 NO」——WindowServer 拒绝该模式组合。换一组常规分辨率再试（如 `1920 1080`、`1512 982`、`1800 1169`）。
- 「applySettings 成功但 3s 内没在 CGGetOnlineDisplayList 里看到新屏」——建了但没挂上。重试一次；仍失败跑 `vd-engine doctor` 看 `displays` 项。

### 镜像探测失败（mirror / unmirror 退出 1）

- 「内屏/虚拟屏 N 不在线」——虚拟屏 id 多半是旧会话留下的：引擎重启后屏是新的一块，id 会变（旧 id 随旧进程消失）。重跑 `vd-engine list` 取当前 id。
- 「镜像未生效：CGDisplayMirrorsDisplay(…)=…」——配置提交了但读回验证 1s 内没通过。重试一次；状态可随时用 `mirror-probe status <id>` 查（只读无副作用）。

### 屏幕分辨率被重置了（字变糊 / 图标变大）

合盖、开盖、建虚拟屏这类显示拓扑变化，有时会让系统把内屏分辨率打回默认档（例如 1800×1169 → 1512×982）。引擎常驻时会把分辨率恢复回原档，并把动作写进日志：

```bash
tail -f ~/Library/Logs/ClamAwake/vd-engine.log
```

典型一行：`检测到分辨率被重置（1800×1169 → 1512×982），已恢复`。引擎自己没有做显示动作时它只记录、不干预，所以你手动改的分辨率不会被改回去。日志超过 2MB 自动轮转为 `vd-engine.log.1`。

还有一种现象容易误判成故障：**两块虚拟屏并存时**（例如 ClamAwake 应用与 DSH 插件各跑一块，或有人在旁边测屏），另一块虚拟屏的生灭会让 WindowServer 重排显示配置，本屏当前档位可能被顺手改写（实测出现过 1800×1169 → 800×600）。处于镜像态时画面由主屏驱动，本屏档位被改写不会当场自愈——镜像成员（slave）的档位不能直接设回；等离开镜像态（合盖、本屏升为主屏）时，护档会按目标档把分辨率恢复回来。所以镜像期间看到档位被改写，不要据此判断护档失效。

### 已存在合盖不睡眠冲突

`vd-engine doctor` 的 `keepalive_running` 为 warn，或 `pgrep -x vd-engine` 有输出时：

- 一个 vd-engine 进程 + 一块 `kya=yes` 屏 + caffeinate 断言 = 一套正在运行的合盖不睡眠。是你（或之前的会话）有意保留的 → 直接复用：`vd-engine list` 取 `kya=yes` 的 id 用，不要重复建屏。
- 要重开一套：`kill -TERM <pid>`（屏随进程消失）→ 重新 `create`。
- 有 `kya=yes` 屏但没有 vd-engine 进程 → 别的虚拟屏工具（如 SimpleDisplay）建的：退出那个工具，或直接用它的屏。
- 多块虚拟屏可并存、也可同时镜像同一内屏（实测可行），屏 id 各自独立。

### 开了自动停止，到点/低电/过热后机器还在耗电？

先看 `status` 的 `gate_service`：**服务模式（`ready`）**自动停止会自动撤闸（`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`），若仍 `sleep_guard=on` 说明 release 失败/对账待收（`shell.log` 有 `auto-release-failed`、`gate.log` 有失败行），点菜单「恢复系统睡眠默认」或再 `stop` 一次即可。**回退模式（未安装/不可用/不匹配）**多半是电池档的残留闸：自动停止只停引擎/虚拟屏/断言（`protecting=no`），不会在无人值守时弹撤闸授权窗，`sleep_guard` 可能仍为 `on`——左键点菜单栏图标 →「恢复系统睡眠默认」并输入管理员密码（或下次手动关闭/退出时撤闸），再读 `pmset -g` 的 `SleepDisabled` 应为 0。注意电池档低电量停止不构成防过放保护。

### 服务状态异常 / 自动恢复没生效？

- `status` 的 `gate_service=not_installed`：未装服务或已卸载 → 电池档走管理员密码；菜单「掌闸服务」→「安装掌闸服务（一次授权，之后开关免密）…」。
- `gate_service=unavailable`（有 pin 但服务不可达/被拒）：常见于换了构建/手工只拷 App 重签后 CDHash 不匹配、改了内容/Info.plist 未重签（SecCode 校验失败）、服务被 bootout、未钉客户端 → 回退管理员密码；看 `launchctl print system/com.clamawake.gate`、`/Library/Logs/ClamAwakeGate/gate.log`（`pin-invalid`/`self-check-failed`/`client-rejected`）；菜单「修复掌闸服务（重新授权）…」重钉（一次管理员授权）。入口探测对 `unavailable` 会短重试一次（总 ≤ ~1.15 秒）。
- `gate_service=mismatch`：App 与 pin/daemon 协议版本不等 → 重装匹配版本（`install.sh` 或重跑安装）。
- 自动恢复没生效：看 `status` 的 `gate_desired`——`no` 表示上次已显式关闭/quit/自动停止/`mode plugged`，或刚做完升级/安装而 root 未确认自动恢复（旧 0.3.11 首次升级、plugged、残留闸、App 未运行 → `resume_desired=0`，`install.sh` 已删本地 resume 键；需手动开启，服务模式重启不自动恢复）；`unknown` 表示 state 读不到（fail-closed，`shell.log` 有 `resume-deferred`）；`resume-denied reason=desired-false` 表示本地 resume 键被伪造/被清。详见 [docs/MAINTENANCE.md](docs/MAINTENANCE.md) 的「掌闸服务运维与排障」。
- 残留闸急救/卸载：`sh install.sh --uninstall` 或菜单卸载；手工急救命令见 [docs/MAINTENANCE.md](docs/MAINTENANCE.md)。

### 为什么没有自动停止？

依次核对：`status` 的 `battery_stop` / `thermal_stop` / `countdown` 是否被关掉；电池规则只在用电池时生效（接电不触发）；电量读不到时不会触发；倒计时默认关，且 app 重启或恢复保活后从进入运行态重新起算；通知不显示不等于没停，以 `status` 与 `~/Library/Logs/ClamAwake/shell.log` 的 `auto-stop` 行为准。

### 点开启却提示未开启 / `status` 是 stopped？

可能被开启前预检拦下：菜单顶部显示「上次未开启：…」，读 `status` 的 `last_auto_stop` 与 `shell.log` 的 `start-blocked` 行；电池档用电池且电量已 `<=` 阈值、或热压力已 `serious` 时不会建屏、也不弹授权（被拒会清掉两拍预告标记，条件恢复后重新 `start` 会先重新预告）。接电、降温或关闭对应规则后再开。如果你原本就在保活中，重复 `start` 是空操作，不会提示未开启。

## 文档

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — 产品分工、掌闸 daemon/租约/协议/确认窗、两档与授权、desired 与自动恢复、自动停止双态、与 LidKeep 的差异
- [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) — 静态/构建/单测/脚本/集成（服务 e2e 1–19）、CLI 契约、自动停止四格、实机验收 A–N、读数位、不能声称的项
- [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) — 构建链、版本/协议闸、runtime 签名与 CDHash、`install.sh`/菜单安装、卸载回滚、发版步骤与发布状态
- [docs/MAINTENANCE.md](docs/MAINTENANCE.md) — 开发环境、测试钩子四条件门禁、掌闸服务运维与排障、版本 bump、历史坑索引
- [SECURITY.md](SECURITY.md) — 权限模型双态、CDHash 锁定与 ad-hoc 残余风险、信任边界、测试门禁、漏洞报告
- [HANDOFF.md](HANDOFF.md) — 项目长期上下文与逐版历史

## 致谢

- [pasky/hidpi-mirror](https://github.com/pasky/hidpi-mirror)
- [xtongs/mirrorscreen](https://github.com/xtongs/mirrorscreen)

两者均为 MIT 许可，是本项目构建虚拟屏的参考实现——只参考了私有 API 的调用形态，未复用代码。

## 许可证

[GPL-3.0](LICENSE)

## 赞赏

如果 ClamAwake 帮到了你，请作者喝杯咖啡：[爱发电](https://afdian.net/a/blackcatbon)

## 署名

ClamAwake is maintained by @zhangweijian97.
