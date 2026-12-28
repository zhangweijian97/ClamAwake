---
name: clamawake
description: 当用户想让 Mac 合盖后继续运行（跑 AI 任务、下载、编译、长时间脚本），或问「合盖后为什么还是睡了 / 怎么让笔记本合盖继续跑」时使用；也用于结束这种保活、把机器恢复到默认睡眠。macOS + Apple Silicon。Use to install and drive ClamAwake (macOS lid-closed keep-awake) for the user.
---

# ClamAwake（macOS 合盖保活）

给智能体的操作手册：把这个工具装上、按用户的意图开启或关闭、知道什么时候可以放心地说「好了」。

## 何时用

- 用户说：合盖继续跑、合上盖子别睡、跑完再关、下载/编译/训练期间别断；
- 用户问：合盖还是睡了、笔记本为什么睡着了；
- 不适用：只想屏幕常亮（`caffeinate -d` 就够）；非 macOS 或非 Apple Silicon。

## 安装（一次，不需要 sudo）

```sh
test -d /Applications/ClamAwake.app && echo installed   # 已装就跳过

# 单命令安装（首选）：
curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh

# DMG 手动安装（备选，单命令不可用时）：
curl -L -o /tmp/ClamAwake.dmg https://github.com/zhangweijian97/ClamAwake/releases/latest/download/ClamAwake.dmg
hdiutil attach /tmp/ClamAwake.dmg -nobrowse -readonly
cp -R "/Volumes/ClamAwake/ClamAwake.app" /Applications/
hdiutil detach "/Volumes/ClamAwake"
```

若目标机器弹「未验证的开发者」，让用户手动右键打开一次；不要用 `xattr` 去清隔离标记。

下文的 `ClamAwake` 指 `/Applications/ClamAwake.app/Contents/MacOS/ClamAwake`，`vd-engine` 指 `/Applications/ClamAwake.app/Contents/Resources/vd-engine`。

## 上手三步

```sh
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # 应用没在跑会自动拉起
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake start --wait # 等到建屏完成或失败
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # 确认 protecting=yes
```

状态输出是 `key=value` 行：`phase` / `display_id` / `protecting` / `login` / `sleep_guard` / `mode` / `power` / `battery_stop` / `thermal_stop` / `countdown` / `countdown_remaining` / `last_auto_stop`（失败时另有 `error`）。`countdown_remaining` 只在运行中且有倒计时时非空；`last_auto_stop` 是进程内值，重启即空，跨重启看 `shell.log`；它同时承载自动停止与预检拒开两种原因（菜单显示「上次自动停止：…」/「上次未开启：…」，日志看 `auto-stop` / `start-blocked` 行）。

`start --wait` 只等到建屏完成；电池档随后还会弹授权窗：允许=保活生效（`status` 读 `protecting=yes` 且 `sleep_guard=on`）；不允许=保活不会开启（回到关闭态），想开再 `start` 一次。保活已在运行/启动中时再执行 `start` 是**纯空操作**（不跑预检、不清 `last_auto_stop`、不发通知、不写日志）。

**授权两拍**：电池档的 `start`/`stop` 若将弹授权窗，**首跑不执行、不弹窗**——stdout 输出 `needs_user_auth=yes` 与 `prompt_text=`，退出码 5。把 `prompt_text` 的原话转达用户、等他说准备好，再重跑同一条命令（5 分钟内有效）——第二拍才真正弹窗；跳过转达直接重跑=预告失效，用户会被突然的弹窗打断。闸已是目标值（免弹路径）不进两拍，直接执行。

## 自动停止（默认开，不弹窗、不进两拍）

- **电量**（默认开，20%）：仅用电池时、电量 `<=` 阈值触发；阈值 5–95（菜单预设 10–50，自定义走 CLI）；读不到电量不触发。`battery-stop on|off|<5-95>`；给数字会同时打开规则。
- **热压力**（默认开）：`ProcessInfo.thermalState` 到 `serious` 或 `critical` 触发，`fair`/`nominal` 不触发；不可调阈值。`thermal-stop on|off`。
- **倒计时**（默认关）：1–1440 分钟；保活进入运行态时起算；运行中改时长从头计时，`off`/`0` 取消；改电量/热规则不重置倒计时。`countdown off|0|<1-1440>`。
- 判定顺序：**热压力 → 倒计时 → 电量**，先命中先返回。进入运行态立即评估 + 每 5s 轮询 + 电源/热状态变化/运行中改规则即时评估。
- **开启前预检**：`start` 前按同一策略（只看电量与热压力）检查；已越线时拒开——不建屏、不弹授权、不进两拍，`status` 为 `phase=stopped` 且 `last_auto_stop=battery|thermal`，日志 `start-blocked`，菜单顶部「上次未开启：…」。**被拒会清掉旧的两拍预告标记**——条件恢复后的下一次 `start` 必须重新 `exit 5` 预告，不会跳过转达直接弹窗；预检拒开**不写也不清** `resumeKeepAliveOnLaunch`（若原为 true 则保留，下次启动条件满足时再尝试恢复）。接电/降温/关规则后再开，不要反复重试。
- 自动停止后：`protecting=no`、`last_auto_stop=battery|thermal|countdown`，菜单顶部「上次自动停止：…」，事件在 `~/Library/Logs/ClamAwake/shell.log`（单行 `auto-stop reason=<原因> <key=value 读数>`，如 `auto-stop reason=battery battery_percent=25 threshold=30`；无 `detail` 字段）。通知是 best-effort，不作判读依据。
- **电池档边界**：插电档自动停止=完整停止、零授权、无残留；电池档自动停止**不自动撤系统级禁睡**，`sleep_guard=on` 可能残留（机器仍不睡）——引导用户点菜单「恢复系统睡眠默认」并输密码（或再 `stop` 一次走授权）。残留态（`protecting=no` + `sleep_guard=on`）再 `stop` 只撤闸；点不允许=闸仍在、保活仍是停的（不要报成「保活还在跑」）。低电量阈值在电池档**不构成防过放保护**；热压力停止只卸载虚拟屏负载。
- **重启语义**：规则持久化；倒计时截止只存内存，app 重启/恢复保活从进入运行态重新起算；`last_auto_stop` 重启即空；退出收尾（quit/SIGTERM）不清 `resumeKeepAliveOnLaunch`（保留 true 供下次启动恢复），只有 `finishStop()`（手动关闭成立/自动停止）清 false。

## 模式（名字反直觉，按覆盖范围起名）

| 值 | 真实语义 | 授权 |
|---|---|---|
| `mode battery`（默认） | 任何情况都不睡（用电池也保） | 开/关保活时各需一次人类授权（弹窗出现时请输入密码），你不能代输密码；闸已在时免弹 |
| `mode plugged` | 只在充电时不睡（电池上合盖会睡） | 零授权 |

选档：用户在电池上也要合盖不睡 → `battery`，把授权那一步交回用户；只插电跑任务 → `plugged`。

## 用户意图 → 动作

| 用户说的 | 你做的 |
|---|---|
| 合盖继续跑 | `start --wait` → `status` 确认 `protecting=yes` |
| 跑完就关 | 同上，并由你负责收尾（见下）；默认已有电量/过热自动停止，想限时可在 `start` 前设 `countdown`（15/30/60 或 1–1440 分钟） |
| 想限时跑 / 到点自动停 | `countdown 15`（或 30/60/1–1440 分钟；运行中改值从头计时）→ `start --wait`；`countdown off`（或 `countdown 0`）取消 |
| 关闭/调整自动停止 | `battery-stop off` / `battery-stop 25`；`thermal-stop off` / `on`；`countdown off` 或分钟数 |
| 保活已经在跑，又调了一次 `start` | 空操作：不跑预检、不清 `last_auto_stop`、不发通知、不写日志；读 `status` 即可 |
| 不用了 / 省电 | `stop` |
| 为什么还是睡了 | `vd-engine doctor` 看 `lid_sleep`，再读 `status` 的 `mode`、`power` |
| 开机自启 | `login on` |

## 验证边界（能向用户声称什么）

- L1 组件：`vd-engine doctor` 五项 pass——只说明环境可用；
- L2 应用：`status` 里 `protecting=yes`——只说明保活在跑；
- L3 结果：合盖后机器没睡——只有人合上盖子才能确认，不要替用户宣布。报告给「组件已就绪，请合盖确认」。

## 收尾（不要留残留）

- 你开的保活由你关：任务结束或用户说「可以了」→ `stop`；**保活在运行中**手动 `stop`（电池档）会弹授权窗：输密码=关干净（`protecting=no` 且 `sleep_guard=off`），点不允许=关闭没有发生、保活还在跑（`protecting=yes`），想关再 stop 一次；
- 收尾判据：`status` 的 `protecting=no` **且** `sleep_guard=off`，且 `vd-engine list` 里没有 `kya=yes` 的屏；
- **发生自动停止时**（`protecting=no` 且 `last_auto_stop=battery|thermal|countdown`）：插电档已完整收尾；电池档若 `sleep_guard=on` 仍不算干净——请用户在场点菜单「恢复系统睡眠默认」并输密码（或再 `stop` 一次走授权），直到 `sleep_guard=off`；若已是自动停止后的残留态（`protecting=no` + `sleep_guard=on`），再 `stop` 只是撤闸，点不允许=闸仍在、保活仍是停的；
- 退出应用用 `quit`（会连同保活一起收掉）；
- 不要 `kill` 别人的 vd-engine 进程——可能是菜单栏应用或另一个工具建的屏。

## 失败处理

- `start` 后 `phase=failed`：读 `error` 行。常见三种——私有类缺失（本机不支持）、分辨率组合被拒（换 1920x1080 再试）、3 秒未上线（重试一次，仍失败跑 doctor）；
- `start` 被预检拦下：不是故障（退出码仍 0）——`phase=stopped`、`last_auto_stop=battery|thermal`、日志 `start-blocked`（菜单「上次未开启：…」）；被拒会清两拍预告标记，条件恢复后重新 `start` 会先返回 `exit 5` 重新预告；接电/降温或关闭对应规则后再开，不要反复重试；
- 退出码 5（授权预告）：不是成功也不是失败——把 `prompt_text` 原话转达用户后重跑；超过 5 分钟重跑=预告过期，会重新出预告；
- 授权飞行中的 `status` 是快照：第二拍返回时弹窗还在等输密码，此刻 status 是飞行前旧值（「进行中」不是「没做」）——落定后重跑 `status`，以 `protecting`/`sleep_guard` 终态行判读；
- 手动 `quit` 命令与 `mode` 切换的授权弹窗不进两拍（弹窗前无预告）——install.sh 换装场景才按协议预告；
- doctor 的 `lid_sleep` 是 warn：需要人类执行 `sudo pmset -a disablesleep 1`，或让用户切到 `battery` 档由应用请求授权——**不要自己尝试 sudo**；
- 已在跑（`keepalive_running` warn 或存在 `kya=yes` 的屏）：复用，不要重复建屏。

## 完整契约

退出码、stdout/stderr 约定、doctor 输出格式，安装、决策表、验证阶梯、收尾，以及 readme 命令（智能体说明书，动手前先读）见仓库 README 的「For AI agents」节：
https://github.com/zhangweijian97/ClamAwake#for-ai-agents

架构、验收（含自动停止四格与不能声称项）、分发与安全边界见仓库 `docs/ARCHITECTURE.md`、`docs/ACCEPTANCE.md`、`docs/DISTRIBUTION.md`、`docs/MAINTENANCE.md`、`SECURITY.md`。
