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

三步：

1. 从 [Releases](../../releases) 下载最新的 `ClamAwake.dmg`，双击打开；
2. 把 ClamAwake 拖进「应用程序」文件夹；
3. 在「应用程序」里**右键 ClamAwake → 打开**（首次需要这样通过 macOS 对未签名应用的保护），菜单栏出现贝壳图标。

点菜单栏图标 →「开启合盖不睡眠」，完成。之后合盖：机器继续跑任务，屏幕熄灭；点「关闭合盖不睡眠」或退出应用即恢复原状。

- **右键单击菜单栏图标**：直接开启 / 关闭合盖不睡眠（隐藏快捷键，不进菜单；左键仍是打开菜单）；
- **合盖不睡眠范围**：菜单里「开启合盖不睡眠」下面有两个选项，默认**任何情况都不睡**：开启与关闭时会各弹一次管理员授权（闸已在时免弹）——系统级禁睡随开关生灭，关掉就是真的恢复默认睡眠，合盖必不睡，无论插着电还是用电池；电脑基本不挪窝？选**只在充电时不睡**（零密码，不动系统设置）；
- 授权行为随所选范围不同：「任何情况都不睡」的开关会各弹一次管理员密码（闸已在时免弹），系统级禁睡随开关生灭；「只在充电时不睡」全程不弹授权窗（虚拟屏镜像 + caffeinate 断言随开关生灭，结构上无残留）。全程不需要打开终端。
- 想开机自启：菜单里勾选「登录时启动」；
- 卸载：退出应用后，把 ClamAwake 从「应用程序」拖进废纸篓即可，无残留。若选了「任何情况都不睡」，卸载前先切到「只在充电时不睡」（撤销系统级禁睡），或手动执行 `sudo pmset -a disablesleep 0`。
- **承诺分级**：「合盖必不睡」由「任何情况都不睡」保证（机制级）；「只在充电时不睡」的行为在 16 寸 MacBook Pro（M 系）上多日实测，不同机型 / 系统版本行为可能不同——遇到合盖仍入睡，请开 issue 反馈（附 `pmset -g log` 最近记录）。

> 当前 DMG 为免签分发（ad-hoc 签名），所以首次打开需要第 3 步的右键操作；正式签名公证后会省去这一步。安全边界与漏洞报告见 [SECURITY.md](SECURITY.md)。

## 自动停止（0.3.11 起）

> 版本注记：0.3.11 尚未发版，当前 Release（0.3.10）不含本节功能；发版后以 Releases 页为准。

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

**电池档的边界与承诺分级（重要）**：

- **插电档自动停止 = 完整停止**：虚拟屏消失、`caffeinate` 退出、`protecting=no`，零授权、无残留。
- **电池档自动停止 = 停保活，不自动撤系统级禁睡闸**：停掉引擎与断言（`protecting=no`），但 `sleep_guard` 可能仍为 `on`——无人在场时不会弹撤闸授权窗。此时机器仍被 pmset 闸保持唤醒，菜单会显示「⚠ 系统级禁睡仍开着（合盖不睡但屏幕会亮着）」与「恢复系统睡眠默认」出口：在场时点它并输入管理员密码即可恢复默认睡眠（或下次手动「关闭合盖不睡眠」/退出时一并撤闸）。
- **因此，电池档的低电量阈值不构成防过放保护**：它只保证停掉虚拟屏与断言，不能保证机器恢复睡眠或电池不再下降；热压力停止同样只卸载虚拟屏负载、不保证降温。无人值守自动撤闸留给后续能力（`goal-18b9e3`）。

**重启语义**：规则配置（开关、阈值、倒计时时长）持久保存；倒计时截止时间只存内存，使用单调时钟计时，app 重启或 `resumeKeepAliveOnLaunch` 恢复保活时**从进入运行态重新起算**；停止或启动失败会清掉倒计时，改电量/热规则不重置倒计时。`last_auto_stop` 同样是进程内值，重启应用后为空；跨重启查事件看 `shell.log`。

**验证状态**：单测与注入读数/假闸的集成测试已通过（15 例 / 98 项）；**过夜级验证、真实低电、真实热压力与真实 pmset 授权窗场景尚未实机测试**，详见 [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md)。

**到这里，你的安装和使用就全部完成了。**后面的章节是写给命令行用户和想了解实现原理的读者的——使用菜单栏应用的你，不需要阅读它们。

## 命令行用户（geek / AI 工程）

菜单栏应用之外，仓库提供两个命令行工具与完整构建链（命令行文本里的 `battery` / `plugged` 是两个选项的内部值：`battery`=任何情况都不睡、`plugged`=只在充电时不睡）：

- `vd-engine` — 虚拟屏引擎（创建 / 查询虚拟屏，含 `doctor` 环境自检）
- `mirror-probe` — 显示器镜像工具（虚拟屏与内屏建立 / 解除镜像）
- 菜单栏壳源码在 `shell/`；`scripts/make-dmg.sh` 一条命令产出 `dist/ClamAwake.dmg`

### 应用自带的命令行（v0.3.4+）

菜单栏应用本身也能被命令行驱动：命令发给正在运行的 app，走的是与菜单、右键完全相同的那条路径，开关状态与图标同步，不会出现两套机制。

```sh
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status      # phase / display_id / protecting / login / sleep_guard / mode / power / battery_stop / thermal_stop / countdown / countdown_remaining / last_auto_stop
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake start --wait # 开合盖不睡眠，等到建屏完成或失败
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake stop
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake toggle      # 同右键
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake login on|off
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake mode plugged|battery   # battery=任何情况都不睡（开关时各需一次授权，闸随开关生灭）；plugged=只在充电时不睡
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake battery-stop on|off|<5-95>   # 电量低时自动停止（默认 20%，仅用电池时）
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake thermal-stop on|off          # 过热时自动停止（默认开，热压力 serious 及以上）
/Applications/ClamAwake.app/Contents/MacOS/ClamAwake countdown off|0|<1-1440>     # 倒计时自动停止（分钟；默认关，运行时起算）
```

app 没在运行时，除 `quit` 外的命令会先用 `open -b com.clamawake.app` 拉起它再执行；输出是 `key=value` 行，可直接给脚本消费。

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

### 安装（agent 可直接执行）

普通用户装的那份 `.app`，你也可以装——不用 sudo，不用终端交互：

```sh
# 单命令安装（首选）：
curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh

# DMG 手动安装（备选，单命令不可用时）：
# 已经装过就跳过，别覆盖正在运行的应用
test -d /Applications/ClamAwake.app && echo installed

curl -L -o /tmp/ClamAwake.dmg https://github.com/zhangweijian97/ClamAwake/releases/latest/download/ClamAwake.dmg
hdiutil attach /tmp/ClamAwake.dmg -nobrowse -readonly
cp -R "/Volumes/ClamAwake/ClamAwake.app" /Applications/
hdiutil detach "/Volumes/ClamAwake"

/Applications/ClamAwake.app/Contents/MacOS/ClamAwake status   # 顺带把应用拉起来并打印状态
```

- `/Applications` 对管理员账号可写（`drwxrwxr-x root:admin`），不需要 sudo；
- 这条路径依赖「curl 下载的产物不带隔离标记」。若目标机器仍弹「未验证的开发者」，让用户手动右键打开一次即可——**不要用 `xattr -d com.apple.quarantine` 去清标记**；
- 版本对账：`/Applications/ClamAwake.app/Contents/Resources/vd-engine version`；
- 下文出现的 `ClamAwake` 指 `/Applications/ClamAwake.app/Contents/MacOS/ClamAwake`，`vd-engine` 指 `/Applications/ClamAwake.app/Contents/Resources/vd-engine`；
- 如果你的运行环境支持 skill，仓库里的 `skills/clamawake/SKILL.md` 是同一套操作的技能形态。

### 决策表（用户意图 → 动作）

| 用户说的 | 你做的 |
|---|---|
| 合盖继续跑 / 别让电脑睡 | `ClamAwake start --wait`，再 `status` 确认 `protecting=yes` |
| 跑完这个任务就关 | 同上；收尾由你负责（见「收尾」）。默认已有电量/过热自动停止；想让它到点自己停，可在 `start` 前设 `countdown`（15/30/60 或 1–1440 分钟，默认不限时） |
| 想限时跑 / 到点自动停 | `ClamAwake countdown 15`（或 30/60/1–1440 分钟；运行中改值从头计时）再 `start --wait`；`countdown off` 取消 |
| 电池/过热自动停太吵或要关 | `battery-stop off` / `thermal-stop off`；重新打开用 `on` 或直接给阈值 `battery-stop 25` |
| 不用了 / 想省电 | `ClamAwake stop` |
| 为什么合盖还是睡了 | `vd-engine doctor` 看 `lid_sleep`，再读 `status` 的 `mode` 与 `power` |
| 开机自启 | `ClamAwake login on` |

`mode` 两个值按「覆盖范围」起名，按字面猜会错：

| 值 | 真实语义 | 授权 |
|---|---|---|
| `mode battery`（默认） | **任何情况都不睡**（用电池也保） | 首次需人类授权一次（你不能代输密码） |
| `mode plugged` | **只在充电时不睡**（电池上合盖会睡） | 全程零授权 |

选档规则：用户在电池上也要合盖不睡 → `battery`，把管理员授权那一步交回用户；只是插电跑任务 → `plugged`。

电池档开启会弹授权窗：允许=保活生效（`status` 读 `protecting=yes` 且 `sleep_guard=on`）；不允许=保活不会开启（回到关闭态），想开再 `start` 一次。

**自动停止（默认开，不弹窗、不进两拍）**：电池档用电池时电量 `<=` 阈值（默认 20%，可配 5–95）、或热压力到 `serious` 及以上（`thermal-stop off` 可关）会自动停掉保活；倒计时默认关，`countdown 15|30|60|<分钟>` 可设 1–1440 分钟（`countdown off` 或 `countdown 0` 取消）。读 `status` 的 `battery_stop` / `thermal_stop` / `countdown` / `last_auto_stop`，自动停止后 `last_auto_stop=battery|thermal|countdown`、`protecting=no`，事件在 `~/Library/Logs/ClamAwake/shell.log`（`auto-stop reason=… <读数>` 行）。**运行中/启动中再执行 `start` 是纯空操作**（不跑预检、不清 `last_auto_stop`、不发通知、不写日志）。开启前会用同一策略预检：已越线时 `start` 被拒开（`phase=stopped`、`last_auto_stop=battery|thermal`、日志 `start-blocked reason=… <读数>`），不建屏、不弹授权、也不出两拍预告；被拒会清掉旧的两拍预告标记，条件恢复后下一次 `start` 必须重新从 `exit 5` 预告开始；预检拒开不写也不清 `resumeKeepAliveOnLaunch`（若原为 true 则保留，下次启动条件满足时再尝试恢复）。**`last_auto_stop` 同时承载自动停止与预检拒开两种原因**——菜单分别显示「上次自动停止：…」/「上次未开启：…」，日志分别看 `auto-stop` / `start-blocked` 行。**电池档自动停止不自动撤系统级禁睡**：`sleep_guard=on` 残留时机器仍不睡，这不是干净收尾——请用户在场点菜单栏「恢复系统睡眠默认」并输密码（或再走一次 `stop` 授权）；低电量阈值在电池档不构成防过放保护。通知是 best-effort，不作判读依据。`last_auto_stop` 是进程内值，重启即空，跨重启看日志。

### 授权两拍（退出码 5）

会弹管理员授权窗的 `start` / `stop`（电池档且闸状态需要变化）走两拍：

1. 首跑**不执行、不弹窗**：stdout 输出 `needs_user_auth=yes` 与 `prompt_text=…`，退出码 **5**；
2. 把 `prompt_text` 里的原话转达用户，等他说准备好，再重跑同一条命令（5 分钟内有效）——第二拍才真正执行并弹窗。

跳过转达直接重跑=预告失效，用户会被突然的弹窗打断；超过 5 分钟重跑重新走第一拍。闸已是目标值（免弹路径）不进两拍，直接执行。`install.sh` 换装时的 quit 撤闸 / 恢复补闸按同一协议预告（同样退出码 5）；**手动 `quit` 命令与 `mode` 切换的授权弹窗不进两拍**（弹窗前无预告——观察结论，是否纳入=改进候选）。

**授权飞行中的 `status` 是快照**：第二拍返回时弹窗还在等用户输密码，此刻的 `status` 是飞行前旧值（「进行中」不是「没做」）——输完密码落定后重跑 `status`，以 `protecting`/`sleep_guard` 终态行判读（2026-11-23 实弹：抢读把已成功的撤闸误读成未发生）。

`ClamAwake readme` ——输出智能体说明书（动手前先读；三时刻最小集+禁言单+验收，运行时面）。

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

- 你开的保活由你关：任务结束或用户说「可以了」→ `stop`；
- 收尾判据：`status` 的 `protecting=no` **且** `sleep_guard=off`，且 `vd-engine list` 里没有 `kya=yes` 的屏；保活在运行中手动 `stop`（电池档）会弹授权窗：输密码=关干净，点不允许=关闭没有发生、保活继续（`protecting=yes`），想关再 stop 一次；
- 若任务期间发生自动停止（`protecting=no` 且 `last_auto_stop=battery|thermal|countdown`）：插电档已完整收尾；**电池档要再读 `sleep_guard`——仍为 `on` 时不算干净**，提醒用户点菜单「恢复系统睡眠默认」并输密码（或再 `stop` 一次走授权），直到 `sleep_guard=off`；若已是自动停止后的残留态（`protecting=no` + `sleep_guard=on`），再 `stop` 只是撤闸，点不允许=闸仍在、保活仍是停的（不要报成「保活还在跑」）；
- 退出应用用 `ClamAwake quit`（会连同保活一起收掉）；
- 不要 `kill` 别的 vd-engine 进程——那可能是菜单栏应用或另一个工具建的屏。

### 错误处理约定

- `start` 被预检拦下不是故障：`phase=stopped`、`last_auto_stop=battery|thermal`，`status` 退出码仍为 0；被拒会清两拍预告标记，条件恢复后重新 `start` 会先返回 `exit 5` 预告；照「接电/降温/关规则后再开」处理，不要反复重试 `start`。
- 参数越界（`battery-stop` 不在 5–95、`countdown` 不在 1–1440 等）CLI 以退出码 2 拒绝；退出码 5 是授权预告，不是失败。

任何非 0 退出码，stderr 都带原因，多数场景带可执行恢复动作（例：`remove` 的完整销毁路径说明；`status` 对离线 id 的「读数不可信」提示；`mirror` 指明哪个 id 不在线）。恢复动作照跑即可；stdout 的 `check=` / `id=` / 读数行才是程序化分支的依据。

## 原理

想了解实现机制的读者看这里。

核心是 macOS 的私有 `CGVirtualDisplay` 类族。这些类没有公开头文件，ClamAwake 用 `NSClassFromString` 取类、`objc_msgSend` 做消息派发，按每个方法的真实 ABI 强转函数指针来调用（Swift 无法给运行时注册的私有 ObjC 类写 extension）。私有类族没有 destroy API——虚拟屏的生命周期等于创建它的进程的生命周期，引擎用 `--hold` 前台常驻来持有屏幕。

合盖侧配合 `caffeinate -d` 显示断言（完整配方见上文）。另外，若你的机型合盖后仍会入睡，需要系统级禁睡：`pmset` 的 `SleepDisabled` 项（需 sudo），工具不代用户设置。`vd-engine doctor` 会读这一项，未禁睡时给出确切命令（见[快速上手](#快速上手命令行)）。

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

多半是电池档的残留闸：自动停止只停引擎/虚拟屏/断言（`status` 里 `protecting=no`），不会在无人值守时弹撤闸授权窗，`sleep_guard` 可能仍为 `on`。左键点菜单栏图标 →「恢复系统睡眠默认」并输入管理员密码（或下次手动关闭/退出时撤闸），再读 `pmset -g` 的 `SleepDisabled` 应为 0。注意电池档低电量停止不构成防过放保护。

### 为什么没有自动停止？

依次核对：`status` 的 `battery_stop` / `thermal_stop` / `countdown` 是否被关掉；电池规则只在用电池时生效（接电不触发）；电量读不到时不会触发；倒计时默认关，且 app 重启或恢复保活后从进入运行态重新起算；通知不显示不等于没停，以 `status` 与 `~/Library/Logs/ClamAwake/shell.log` 的 `auto-stop` 行为准。

### 点开启却提示未开启 / `status` 是 stopped？

可能被开启前预检拦下：菜单顶部显示「上次未开启：…」，读 `status` 的 `last_auto_stop` 与 `shell.log` 的 `start-blocked` 行；电池档用电池且电量已 `<=` 阈值、或热压力已 `serious` 时不会建屏、也不弹授权（被拒会清掉两拍预告标记，条件恢复后重新 `start` 会先重新预告）。接电、降温或关闭对应规则后再开。如果你原本就在保活中，重复 `start` 是空操作，不会提示未开启。

## 文档

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — 产品分工、两档与授权、残留态、控制通道、自动停止策略、与 LidKeep 的差异
- [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) — 静态/构建/测试命令、CLI 契约、自动停止四格、读数位、不能声称的项
- [docs/DISTRIBUTION.md](docs/DISTRIBUTION.md) — 构建链、版本同步与版本闸、ad-hoc 分发、`install.sh`、发版步骤、已知边界
- [docs/MAINTENANCE.md](docs/MAINTENANCE.md) — 开发环境、测试钩子约定、版本 bump、历史坑索引
- [SECURITY.md](SECURITY.md) — 权限模型、自动停止残留风险、漏洞报告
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
