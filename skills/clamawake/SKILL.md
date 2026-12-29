---
name: clamawake
description: 当用户想让 Mac 合盖后继续运行（跑 AI 任务、下载、编译、长时间脚本），或问「合盖后为什么还是睡了 / 怎么让笔记本合盖继续跑」时使用；也用于结束这种保活、把机器恢复到默认睡眠。macOS + Apple Silicon。Use to install and drive ClamAwake (macOS lid-closed keep-awake) for the user.
---

# ClamAwake（macOS 合盖保活）

给智能体的操作手册：把这个工具装上、按用户的意图开启或关闭、知道什么时候可以放心地说「好了」。**适用版本 0.4.0（开关免密 B）**：安装时会装一个 root 掌闸服务；装好后电池档开关/退出走 App 内确认窗（点「允许」即可、无需输入管理员密码）；未安装或服务异常时自动回退管理员密码路径。

## 何时用

- 用户说：合盖继续跑、合上盖子别睡、跑完再关、下载/编译/训练期间别断；
- 用户问：合盖还是睡了、笔记本为什么睡着了；
- 不适用：只想屏幕常亮（`caffeinate -d` 就够）；非 macOS 或非 Apple Silicon。

## 安装（一次管理员授权，装掌闸服务）

```sh
test -d /Applications/ClamAwake.app && echo installed   # 已装就跳过

# 单命令安装（首选；也是两拍：先 exit 5 预告，转达后 5 分钟内重跑才弹这一次管理员授权窗）：
curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh

# DMG 手动安装（备选，单命令不可用时）：
curl -L -o /tmp/ClamAwake.dmg https://github.com/zhangweijian97/ClamAwake/releases/latest/download/ClamAwake.dmg
hdiutil attach /tmp/ClamAwake.dmg -nobrowse -readonly
cp -R "/Volumes/ClamAwake/ClamAwake.app" /Applications/
hdiutil detach "/Volumes/ClamAwake"
```

- **已装旧版（如 0.3.11）要升级 / 开关免密** → 仍运行 `install.sh`（换装 + 装掌闸服务，同样只需一次授权）；只 `cp -R` App 不装服务只会得到回退模式。
- **安装需要一次管理员授权**：`install.sh` 首跑只输出 `needs_user_auth=yes` + `prompt_text=`、退出码 5（不弹窗、不改动）；把 `prompt_text` 原话转达用户，等他说准备好，**5 分钟内重跑同一条命令**才弹这一次管理员密码窗（root 事务一次装好 App + 掌闸服务 + 锁定这份构建）。取消 = 退出码 4（未安装、未改动）；失败 = 退出码 1。**升级是否自动恢复由 root 自行判定**：只有旧 root state 有效且 `desired=true` 且 `gate_owned=true` 才自动恢复保活；旧 0.3.11 首次升级、plugged、残留闸、App 未运行、state 损坏 → 不自动恢复并删除本地 `resumeKeepAliveOnLaunch` 键，需手动开启（菜单或 CLI 两拍+确认窗）。**安装/升级/卸载会同时按实际 `pmset` 与旧 state 清残留禁睡闸**（`SleepDisabled=1` 或旧 state owned → 先 `pmset 0` 并核对 0）；首跑 `prompt_text` 已如实写明「仅旧 root state `desired=true` 且 `gate_owned=true` 自动恢复、其余需手动开启、会清残留闸」。
- **手工 DMG 用户**：拖进 `/Applications` 后不会自动装服务——电池档先走管理员密码；请用户在菜单栏菜单「掌闸服务」→「安装掌闸服务（一次授权，之后开关免密）…」点一次授权；装好后开关免密。
- 若目标机器弹「未验证的开发者」，让用户手动右键打开一次；不要用 `xattr` 去清隔离标记。
- 升级/修复（换构建 → CDHash 变）也要这一次管理员授权；`install.sh` 换装会自动重钉（仍只弹一次授权）；手工换 App 后 CDHash 不匹配 → 菜单「修复掌闸服务（重新授权）…」。
- 卸载掌闸服务：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」（若电池档保护中会先提示停止保活），或 `sh install.sh --uninstall`（两拍 + 一次管理员授权；输出 `gate_service=not_installed`）。卸载后自动回退管理员密码授权；把 App 拖废纸篓不会删服务文件——先卸载服务。

下文的 `ClamAwake` 指 `/Applications/ClamAwake.app/Contents/MacOS/ClamAwake`，`vd-engine` 指 `/Applications/ClamAwake.app/Contents/Resources/vd-engine`。

## 上手三步

```sh
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # 应用没在跑会自动拉起
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake start --wait # 等到建屏完成或失败
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # 确认 protecting=yes
```

状态输出是 `key=value` 行：`phase` / `display_id` / `protecting` / `login` / `sleep_guard` / `mode` / `power` / `battery_stop` / `thermal_stop` / `countdown` / `countdown_remaining` / `last_auto_stop`，0.4.0 **追加 5 行只读字段**（旧字段与顺序不变）：`gate_service=ready|not_installed|unavailable|mismatch`、`gate_lease=held|none`、`gate_pending=confirm|apply|空`、`gate_last_result=applied|cancelled|timeout|failed|空`、`gate_desired=yes|no|unknown`。`countdown_remaining` 只在运行中且有倒计时时非空；`last_auto_stop` 是进程内值，重启即空，跨重启看 `shell.log`；它同时承载自动停止与预检拒开两种原因（菜单显示「上次自动停止：…」/「上次未开启：…」，日志看 `auto-stop` / `start-blocked` 行）；失败时另有 `error`。

`start --wait` 只等到建屏完成；电池档随后还会弹窗：服务模式弹 App 内**确认窗**（点「允许」=保活生效、无需输入管理员密码；点「取消」或 120 秒不点=开启回滚，`phase=stopped`），回退模式弹系统管理员密码窗（允许=保活生效；不允许=回滚）。保活已在运行/启动中时再执行 `start` 是**纯空操作**（不跑预检、不清 `last_auto_stop`、不发通知、不写日志）。

## 授权两拍（会改闸的 CLI 命令全部适用）

`start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit` 中凡会改闸的，**首跑不执行、不弹窗**——stdout 输出 `needs_user_auth=yes` 与 `prompt_text=`，退出码 5。把 `prompt_text` 的原话转达用户、等他说准备好，再重跑同一条命令（5 分钟内有效）——第二拍才真正弹窗；跳过转达直接重跑=预告失效，用户会被突然的弹窗打断。闸已是目标值（免弹路径）不进两拍，直接执行。`prompt_text` 会写明是哪种窗：

- 服务模式（`gate_service=ready`）→ **App 内确认窗**：`请点击『允许』…（无需输入管理员密码）`；
- 回退模式（`not_installed`/`unavailable`/`mismatch`）→ **系统管理员授权窗**：`输密码以…`。

**第二拍立即返回状态快照**（exit 0，不等待点击；`start --wait` 也只是等到非 starting）——**不要报「已生效」**，轮询 `status`（0.5–1s 间隔，最多约 150s 覆盖 120 秒确认窗超时）直到 `gate_pending=` 为空且 `gate_last_result` 落定；`quit` 等到进程消失/控制端口不可达。`gate_pending=confirm`=确认窗等点击；`gate_pending=apply`=密码窗/RPC/落闸/重连在途；飞行中不要抢读终态。

**取消/超时 = 不改闸**（`gate_last_result=cancelled|timeout`）：开启类回滚（`phase=stopped`、`resumeKeepAliveOnLaunch=false`）；关闭类保持原状（运行中继续、残留态仍停）；`mode` 整个换档不生效；`quit` 服务模式**不退出**、保活与闸不变（回退模式 quit 取消仍照退，0.3.11 旧行为）。无闸可退的 `quit` 直接 `bye` 退出（服务模式仍清自动恢复授权）。

非闸命令永不进两拍：`status`、`login on|off`、`battery-stop`、`thermal-stop`、`countdown`、`readme`、`help`。菜单点击/右键/自动停止/退出收尾不弹确认窗、不走两拍。

## 自动停止（默认开；不弹窗、不进两拍）

- **电量**（默认开，20%）：仅用电池时、电量 `<=` 阈值触发；阈值 5–95（菜单预设 10–50，自定义走 CLI）；读不到电量不触发。`battery-stop on|off|<5-95>`；给数字会同时打开规则。
- **热压力**（默认开）：`ProcessInfo.thermalState` 到 `serious` 或 `critical` 触发，`fair`/`nominal` 不触发；不可调阈值。`thermal-stop on|off`。
- **倒计时**（默认关）：1–1440 分钟；保活进入运行态时起算；运行中改时长从头计时，`off`/`0` 取消；改电量/热规则不重置倒计时。`countdown off|0|<1-1440>`。
- 判定顺序：**热压力 → 倒计时 → 电量**，先命中先返回。进入运行态立即评估 + 每 5s 轮询 + 电源/热状态变化/运行中改规则即时评估。
- **开启前预检**：`start` 前按同一策略（只看电量与热压力）检查；已越线时拒开——不建屏、不弹授权/确认、不进两拍，`status` 为 `phase=stopped` 且 `last_auto_stop=battery|thermal`，日志 `start-blocked`，菜单顶部「上次未开启：…」。**被拒会清掉旧的两拍预告标记**——条件恢复后的下一次 `start` 必须重新 `exit 5` 预告，不会跳过转达直接弹窗；预检拒开**不写也不清** `resumeKeepAliveOnLaunch`（若原为 true 则保留，下次启动条件满足时再尝试恢复；服务模式下还须 `desired=true`）。接电/降温/关规则后再开，不要反复重试。
- 自动停止后：`protecting=no`、`last_auto_stop=battery|thermal|countdown`，菜单顶部「上次自动停止：…」，事件在 `~/Library/Logs/ClamAwake/shell.log`（单行 `auto-stop reason=<原因> <key=value 读数>`，如 `auto-stop reason=battery battery_percent=25 threshold=30`；无 `detail` 字段）。通知是 best-effort，不作判读依据。
- **收尾边界（双态，关键）**：
  - **服务模式（`gate_service=ready`）**：自动停止会经服务自动撤闸并清自动恢复授权——`sleep_guard=off`、`gate_lease=none`、`gate_last_result=applied`、`gate_desired=no`、无残留，下次启动不自动恢复（`shell.log` 有 `gate-write path=service action=release source=auto`）。低电量阈值在电池档仍**不构成防过放保护**。
  - **回退模式（未安装/不可用/不匹配）**：保留旧边界——电池档自动停止**不自动撤系统级禁睡**，`sleep_guard=on` 可能残留（机器仍不睡）；请用户在场点菜单栏「恢复系统睡眠默认」并输入管理员密码（或再 `stop` 一次走授权）。插电档自动停止=完整停止、零授权、无残留。
  - 残留态（`protecting=no` + `sleep_guard=on`）再 `stop` 只撤闸；点不允许=闸仍在、保活仍是停的（不要报成「保活还在跑」）。
- **重启语义**：规则持久化；倒计时截止只存内存，app 重启/恢复保活从进入运行态重新起算；`last_auto_stop` 重启即空。

## 模式（名字反直觉，按覆盖范围起名）

| 值 | 真实语义 | 授权（服务模式） | 授权（回退模式） |
|---|---|---|---|
| `mode battery`（默认） | 任何情况都不睡（用电池也保） | 改闸时两拍 + App 确认窗（点「允许」，无需输入管理员密码）；闸已在（已持租约）则免弹 | 改闸时两拍 + 管理员密码窗；闸已在则免弹 |
| `mode plugged` | 只在充电时不睡（电池上合盖会睡） | 零授权（不涉闸；若从 battery 切换且持租约/闸在 → 两拍 + 确认窗） | 同左（涉及撤闸时两拍 + 密码窗） |

选档：用户在电池上也要合盖不睡 → `battery`，把授权/确认那一步交回用户；只插电跑任务 → `plugged`。`mode` 切换现在凡改闸都进两拍（取消=整个换档不生效，`mode` 保持原值）。

## 自动恢复以 root `desired` 为准（服务模式）

- 服务模式下**启动自动恢复**、**失联重连**、adopt 前都现读 daemon `state.desired`；`status` 的 `gate_desired=yes|no|unknown` 是判读口。本地 `resumeKeepAliveOnLaunch` 只是提示，**伪造 resume 无效**：`desired=false` 时即使 `defaults write com.clamawake.app resumeKeepAliveOnLaunch -bool true` + `keepAliveMode=battery` 也不启动、不 hold、不弹确认窗，App 清本地键并记 `resume-denied reason=desired-false`。**`.resume` 决策带票据（绑定 decision/mode/路径/desired），真正 hold 前再读一次 `state.desired`，非 true 不 hold**；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；回退路径不转成服务路径无确认 hold；2.5 秒重试每次重新评估 desired/mode。
- `desired=true` 只在显式开启（确认窗允许/菜单开启/已核 desired 的恢复或重连）后成立；显式关闭（stop/quit/自动停止/mode plugged/引擎收尾/卸载前）会把它置 false。**服务模式 quit 后不自动恢复**（stop/自动停止/mode plugged 之后同理）——重启 App 需手动重新 `start`（两拍）；回退模式沿用本地键旧行为（升级后本地键被删，同样不自动恢复）。
- 崩溃/断连/daemon 重启/开机对账不清 `desired`：服务模式 App 被杀/崩溃 → 断连自动撤闸（≤2s）、desired 保留；重启 App（本地 resume 键仍在且 desired=true）→ 自动恢复保活与闸（不弹确认窗）。`desired` 读取失败 → fail-closed（不自动启动、保留本地键、记 `resume-deferred reason=desired-unknown`）。
- **换装/安装**：root 自行读取旧 root state 与实际 `pmset`——仅当旧 state 有效且 `desired=true` 且 `gate_owned=true` 才 `resume_desired=1`（自动恢复 battery 保活）；旧 0.3.11 首次升级、plugged 保活、残留闸、App 未运行、state 损坏 → `resume_desired=0`，`install.sh` 删除本地 resume 键、不自动拉起保活，需手动开启（评审 I-2）。

## 用户意图 → 动作

| 用户说的 | 你做的 |
|---|---|
| 合盖继续跑 | 先按原话与 `status` 的 `power` 选档（见下），`start --wait` → 轮询 `status` → 确认 `protecting=yes` 且（服务模式）`gate_lease=held` / `gate_pending=` 空 / `gate_last_result=applied` |
| 跑完就关 | 同上，并由你负责收尾（见下）；默认已有电量/过热自动停止，想限时可在 `start` 前设 `countdown`（15/30/60 或 1–1440 分钟） |
| 想限时跑 / 到点自动停 | `countdown 15`（或 30/60/1–1440 分钟；运行中改值从头计时）→ `start --wait`；`countdown off`（或 `countdown 0`）取消 |
| 关闭/调整自动停止 | `battery-stop off` / `battery-stop 25`；`thermal-stop off` / `on`；`countdown off` 或分钟数 |
| 保活已经在跑，又调了一次 `start` | 空操作：不跑预检、不清 `last_auto_stop`、不发通知、不写日志；读 `status` 即可 |
| 不用了 / 省电 | `stop`（CLI：两拍；服务模式确认窗点允许=关干净；取消=关闭未发生） |
| 为什么还是睡了 | `vd-engine doctor` 看 `lid_sleep`，再读 `status` 的 `mode`、`power`、`gate_*` |
| 开机自启 | `login on` |
| 看服务状态 / 修复 / 卸载 | 读 `status` 的 `gate_service`；异常走菜单「掌闸服务」→「修复掌闸服务（重新授权）…」；卸载走菜单或 `install.sh --uninstall` |

**选档顺序重要**：`start` 用当前档位。插电跑任务→先 `mode plugged`（不涉闸、零授权）再 `start --wait`；用户明说电池上也要保→`mode battery`（会改闸：服务模式确认窗/回退密码窗，先两拍预告）再 `start --wait`。原话未提电池且当前插电→先 plugged，并告知一句：「以后电池上也要保的话说一声，改档会需要确认/授权。」

## 验证边界（能向用户声称什么）

- L1 组件：`vd-engine doctor` 五项 pass——只说明环境可用；
- L2 应用：`status` 里 `protecting=yes`——只说明保活在跑（服务模式另看 `gate_lease=held` 与 `sleep_guard=on`）；
- L3 结果：合盖后机器没睡——只有人合上盖子才能确认，不要替用户宣布。报告给「组件已就绪，请合盖确认」。

## 收尾（不要留残留）

- 你开的保活由你关：任务结束或用户说「可以了」→ `stop`（或 `quit` 退出应用）；跑完（被自动停掉）也检查终态。
- **收尾判据**：`status` 的 `protecting=no` **且** `sleep_guard=off`，且 `vd-engine list` 里没有 `kya=yes` 的屏；**服务模式**另确认 `gate_lease=none`、`gate_pending=` 空、`gate_last_result=applied`（`gate_desired=no` 表示已清自动恢复授权）。
- **运行中手动 `stop`（电池档）**：服务模式弹确认窗——点允许=关干净（`protecting=no` 且 `sleep_guard=off`、`gate_lease=none`），点取消/120 秒超时=关闭没有发生、保活还在跑（`protecting=yes`），想关再 `stop` 一次（重新两拍）；回退模式输密码=关干净，不允许=关闭没有发生。
- **发生自动停止时**（`protecting=no` 且 `last_auto_stop=battery|thermal|countdown`）：**服务模式已自动收干净**（`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`）——若 `sleep_guard=on` 说明 release 失败/对账待收，菜单「恢复系统睡眠默认」或再 `stop`；**回退模式**插电档已完整收尾，电池档若 `sleep_guard=on` 仍不算干净——请用户在场点菜单「恢复系统睡眠默认」并输密码（或再 `stop` 一次走授权），直到 `sleep_guard=off`；残留态再 `stop` 只是撤闸，点不允许=闸仍在、保活仍是停的。
- 退出应用用 `quit`：服务模式有闸时两拍 + 确认窗——允许=撤闸后退出（`gate_desired` 随之为 no，下次启动不自动恢复）；取消/超时=不退出；无闸可退时直接 `bye` 并清 desired。回退模式沿用旧行为。
- 不要 `kill` 别人的 vd-engine 进程——可能是菜单栏应用或另一个工具建的屏。
- 卸载服务用菜单或 `install.sh --uninstall`；不要只删 `/Library` 里单个文件。

## 失败处理

- `start` 后 `phase=failed`：读 `error` 行。常见三种——私有类缺失（本机不支持）、分辨率组合被拒（换 1920x1080 再试）、3 秒未上线（重试一次，仍失败跑 doctor）；
- `start` 被预检拦下：不是故障（退出码仍 0）——`phase=stopped`、`last_auto_stop=battery|thermal`、日志 `start-blocked`（菜单「上次未开启：…」）；被拒会清两拍预告标记，条件恢复后重新 `start` 会先返回 `exit 5` 重新预告；接电/降温或关闭对应规则后再开，不要反复重试；
- 退出码 5（授权预告）：不是成功也不是失败——把 `prompt_text` 原话转达用户后重跑；超过 5 分钟重跑=预告过期，会重新出预告；
- 授权飞行中的 `status` 是快照：第二拍返回时窗还开着，此刻 `gate_pending` 非空、其余字段可能是旧值——落定后重跑 `status`，以 `gate_pending=` 空后的 `gate_last_result` + `protecting`/`sleep_guard`/`gate_lease`/`mode` 终态判读；
- 用户点「取消」/不点（120 秒超时）：`gate_last_result=cancelled|timeout` 报「用户取消/未操作，未改动」/「确认窗超时，未改动」；开启类想开再走一次 `start`（重新两拍），关闭类/`mode`/`quit` 保持原状（服务模式 quit 不退出）；回退模式 quit 取消仍退出；**重连期间**的 CLI `stop`/`mode`/`quit` 确认被取消：重连继续恢复租约/保护（`gate_pending=apply` 不卡死），只有允许后实际撤闸/换档/退出才取消重连；
- 确认窗在 App 后台没看到：提示用户看屏幕/菜单栏；不要反复重跑第二拍（标记已消费，再跑会重新首拍）；`gate_pending=confirm` 可观测，超时后 `gate_last_result=timeout`；
- **服务不可用/不匹配**：`gate_service=unavailable`（有 pin 但服务不可达/被拒/被 bootout，或改内容/Info.plist 未重签导致 SecCode 校验失败、换构建重签后 CDHash 不匹配）或 `mismatch`（协议版本不等）时自动回退管理员密码路径（`not_installed` 时菜单给安装入口）；入口探测对 `unavailable` 会短重试一次（总 ≤ ~1.15 秒）；菜单「修复掌闸服务（重新授权）…」重钉即可；已持租约后服务失联：App 4 秒内重连（须 `gate_desired=yes`），失败则回滚保活/撤闸并记 `gate-lease-lost action=rollback`（`protecting=no`、`gate_lease=none`、`gate_last_result=failed`、`resumeKeepAliveOnLaunch=false`）——修好服务后重新 `start`（两拍）；
- **服务模式 hold/release 失败**：不回退弹密码窗（已进入服务 RPC，入口探测为 ready）；开启失败回滚保活、关闭失败保持原状、自动停止失败记 `auto-release-failed` 并重试 1 次、仍失败则菜单显示残留警告（用「恢复系统睡眠默认」或下次 stop 收）；下次操作入口探测到服务不可用会自动回退；
- **自动恢复没发生**：先看 `gate_desired`（`no`=上次已显式关闭/quit/自动停止/mode plugged，或刚升级/安装而 root 未确认自动恢复——旧 0.3.11 首次升级、plugged、残留闸、App 未运行 → `resume_desired=0`、本地 resume 键已删，需手动开启；`unknown`=desired 读不到，`resume-deferred` fail-closed）；本地 resume 键只是提示，伪造无效（`resume-denied`）；
- doctor 的 `lid_sleep` 是 warn：需要人类执行 `sudo pmset -a disablesleep 1`，或让用户切到 `battery` 档由应用请求授权——**不要自己尝试 sudo**；装好掌闸服务后，直接 `sudo pmset` 还会与服务的独占闸冲突，不要做；
- 已在跑（`keepalive_running` warn 或存在 `kya=yes` 的屏）：复用，不要重复建屏；
- 环境 unsupported（私有类缺失）：这台机器不支持，如实报，不换机器强试。

## 测试环境变量门禁（不要在生产设置）

全部 `CLAMAWAKE_TEST_*`（共 12 个：PORT/SLEEP_GUARD/LOG_DIR/BATTERY_PERCENT/ON_BATTERY/THERMAL/ENGINE_PATH/ENGINE_FAKE_RUNNING/GATE_*）仅在**测试签名副本**生效：`CLAMAWAKE_TEST_PORT` 已设、`Bundle.main.bundleIdentifier` 非 nil 且 ≠ 生产 id、**本进程代码签名 identifier == bundle id 且 ≠ 生产 id**（四条件同时成立；symlink/裸路径启动真构建、改 Info.plist 不重签都不生效）。生产安装环境**不要设置**这些变量。自动化集成用假引擎 stub（`CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` + `CLAMAWAKE_TEST_ENGINE_PATH`），不启动真实 `vd-engine`、不建虚拟屏。

## 完整契约

退出码、stdout/stderr 约定、doctor 输出格式、安装、决策表、验证阶梯、收尾，以及 `readme` 命令（智能体说明书，动手前先读）见仓库 README 的「For AI agents」节：
https://github.com/zhangweijian97/ClamAwake#for-ai-agents

架构、验收（含服务 e2e 场景、实机 A–N 与不能声称项）、分发、维护、安全边界见仓库 `docs/ARCHITECTURE.md`、`docs/ACCEPTANCE.md`、`docs/DISTRIBUTION.md`、`docs/MAINTENANCE.md`、`SECURITY.md`。
