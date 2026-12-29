import Foundation

// ClamAwake 智能体版 README（readme 命令输出，goal-bf4501 to A 通道）——产品给智能体的课：三时刻三件套+失败退路+验收。
// 0.4.0（开关免密 B）：安装一次管理员授权、两拍 + App 确认窗/回退管理员密码窗、mode/quit 两拍、
// 新 status 字段、自动停止/崩溃双态、自动恢复以 daemon desired 为准（伪造 resume 无效）、卸载/回退。
// 已同步评审修复后口径：C-1 四条件签名门禁、C-2 恢复票据/现读 desired/重试重评、I-1 重连中取消确认、I-2 升级由 root 旧 state 接续。
// 转达比理解便宜：材料具体到句，怎么组织语言归 agent。文案改动须同步 SKILL.md 与 README agent 节（teach test 检漂移）。
enum AgentReadme {
    static let text = """
    # ClamAwake 智能体说明书（0.4.0）

    > 这份说明书教你把 ClamAwake 装好、开好、收好——以及哪些话该对用户说、哪些不许说。
    > 材料与边界在这里，怎么组织语言归你。缺材料时宁可少说，不编造。

    ## 时刻一·开启前

    **该说（最小集）**
    - 一句预期：「装好之后合盖，机器继续跑，屏幕不亮。」
    - 安装预告（一次管理员授权）：「安装会弹一次管理员密码窗，用来装掌闸服务；装好之后电池档开关和退出都不用再输密码，App 内点『允许』即可。之后每次升级/修复也要这一次授权。」
    - 授权预告（会改闸的每条命令）：「电池档开关/切换档位/退出如果会改系统禁睡，命令会先返回预告（needs_user_auth=yes），我转达后你准备好，我再重跑同一条命令；服务模式下 App 会弹一个确认窗，点『允许』即可，无需输入管理员密码；点『取消』或 120 秒不点＝没改。」
    - 自动停止一句（可选）：「默认电量降到 20%（用电池时）或设备过热会自动停止；服务模式下自动停止会顺带恢复系统默认睡眠，不留残留；需要限时可说时长，默认不限时。」

    **该做（命令与读数，按序）**
    - 装：`curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh`
      - install.sh 也是两拍：首跑只输出 `needs_user_auth=yes` 与 `prompt_text=`、退出码 5（不弹窗、不改动）；把 prompt_text 原话转达用户，等他说准备好，5 分钟内重跑同一条命令才弹这一次管理员授权窗。取消=退出码 4（未安装、未改动）。**升级是否自动恢复由 root 自行判定**：仅当旧 root state 有效且 `desired=true` 且 `gate_owned=true` 才自动恢复 battery 保活；旧 0.3.11 首次升级、plugged 保活、残留闸、App 未运行、state 损坏 → 不自动恢复，`install.sh` 删除本地 `resumeKeepAliveOnLaunch` 键，需手动开启（菜单或 CLI 两拍+确认窗）。
      - 手工 DMG 用户：把 App 拖进 /Applications 后，在菜单栏菜单「掌闸服务」→「安装掌闸服务（一次授权，之后开关免密）…」点一次授权；装好前电池档走管理员密码，装好后开关免密。
    - 先判档再开（顺序重要——start 用当前档位，不判情境）：按用户原话与 `status` 的 `power` 读数选档，`mode plugged|battery` 切好档**再** `start --wait`。插电跑任务→`mode plugged`（不改闸、零授权）；用户明说电池上也要保→`mode battery`（会改闸：服务模式确认窗/回退模式管理员密码窗，先按两拍预告）。原话未提电池且当前插电→先 plugged，并告知一句：「以后电池上也要保的话说一声，改档会需要确认/授权。」
    - 两拍（会改闸的命令必读）：`start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit` 中凡会改闸的，**首跑不执行、不弹窗**——输出 `needs_user_auth=yes` 与 `prompt_text=`，退出码 5。先把 `prompt_text` 里的原话转达用户（它写明是「确认窗…无需输入管理员密码」还是「管理员授权窗…输密码」），等他说准备好，再重跑同一条命令（5 分钟内有效）——第二拍才真正弹窗。跳过转达直接重跑=预告失效，用户会被突然的弹窗打断。非闸命令（`status`、`login`、`battery-stop`、`thermal-stop`、`countdown`、`readme`、`help`）永不进两拍。
    - 自动停止（默认开，不弹窗、不进两拍）：电量 ≤20%（仅用电池）、热压力 serious 及以上会自动停；要限时跑就 `countdown 15|30|60|<分钟>` 再 `start`（默认不限时）。读 `status` 的 `battery_stop`/`thermal_stop`/`countdown`/`last_auto_stop`；改规则用 `battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1-1440>`。
    - 验：同路径 `status`，读 `protecting=yes`（读数，不是感觉）；`countdown_remaining` 是剩余秒数（仅运行中且有倒计时），`last_auto_stop` 是空或 battery/thermal/countdown。
    - `status` 0.4.0 追加 5 行（旧字段与顺序不变）：`gate_service=ready|not_installed|unavailable|mismatch`、`gate_lease=held|none`、`gate_pending=confirm|apply|空`、`gate_last_result=applied|cancelled|timeout|failed|空`、`gate_desired=yes|no|unknown`。

    **该停（禁言单）**
    - 不铺原理：虚拟屏、caffeinate、pmset、引擎进程、掌闸服务 XPC、租约——问到才讲
    - 不问操作问题：怎么装、在哪个菜单、选哪个档位——按上面规则判
    - 不替用户宣布「已生效」：合盖效果只有合盖能确认。说「组件已就绪，请合盖确认」；第二拍返回≠已生效（见时刻二轮询）
    - 不反复重跑第二拍：确认窗已经弹出后，标记已消费，再跑会重新首拍；提示用户看屏幕/菜单栏

    ## 时刻二·开启后

    **该说**
    - 第二拍怎么报：第二拍立即返回状态快照（exit 0），**不要报「已生效」**——轮询 `status`（间隔 0.5–1s，最多约 150s 覆盖 120 秒确认窗超时）直到 `gate_pending=` 为空且 `gate_last_result` 落定；`quit` 则等到进程消失、控制端口不可达。
    - 判读终态：
      - 开启类（start/mode battery）：允许并落定 → `protecting=yes`、`sleep_guard=on`（服务模式另有 `gate_lease=held`）、`gate_last_result=applied`；取消/超时/失败 → 开启回滚：`phase=stopped`、`protecting=no`、`sleep_guard=off`、`gate_lease=none`、`gate_last_result=cancelled|timeout|failed`。
      - 关闭类（stop/mode plugged）：允许 → `protecting=no`（mode plugged 时保活仍在 `protecting=yes`）、`sleep_guard=off`、`gate_lease=none`、`gate_last_result=applied`；取消/超时 → 关闭未发生：运行中 `protecting=yes`、`sleep_guard=on`（服务模式 `gate_lease=held`）、`gate_last_result=cancelled|timeout`；残留态（`protecting=no` 且 `sleep_guard=on`）闸仍 on、保活仍停。
      - `mode` 取消/超时 → 整个换档不生效：`mode` 保持原值、闸保持原状。
      - `quit`：服务模式允许 → `release` 落定后进程退出、`gate_last_result=applied`、下次启动不自动恢复；取消/超时 → **不退出**，保活与闸保持原样、`gate_last_result=cancelled|timeout`。回退模式 quit 沿用旧行为：触发终止链弹管理员密码窗，`stdout` 为 `bye`，取消也照退（残留闸留给菜单出口）。无闸可退的 quit 直接 `bye` 退出（服务模式仍会清掉自动恢复授权）。
      - `gate_last_result=failed`：读 `error` 行与 `~/Library/Logs/ClamAwake/shell.log`（`gate-write`/`gate-lease-lost`/`auto-release-failed`）。
    - 收尾约定：你开的保活由你关——任务结束或用户说「不用了」→ `stop`（或 `quit`）。服务模式下对用户说：「App 会弹确认窗，点『允许』就关；点『取消』或 120 秒不点则保活继续。」取消后想关再走一次 `stop`（重新两拍、重新弹窗）。
    - 自动停止怎么报：状态变 `protecting=no`，`last_auto_stop=battery|thermal|countdown`，事件日志在 `~/Library/Logs/ClamAwake/shell.log`（auto-stop 行）。**服务模式自动停止会自动撤闸并清自动恢复授权**：`sleep_guard=off`、`gate_lease=none`、`gate_last_result=applied`、无残留，下次启动不自动恢复。**回退模式（未安装/不可用/不匹配）保留旧边界**：自动停止不自动撤系统级禁睡——`sleep_guard=on` 时机器仍不睡；请用户在场时点菜单栏「恢复系统睡眠默认」并输密码（或下次 `stop` 时撤）。低电量阈值在电池档不是防过放保护。
    - 崩溃/被杀：**服务模式**由掌闸服务兜底——App 被杀/崩溃，连接断开即自动撤闸（≤2 秒）；若上次是显式开启且未被显式关闭（daemon `desired=true`），重启 App 后自动恢复保活与闸（不弹确认窗）；**回退模式没有自愈**，残留闸需菜单出口或下次 stop。
    - 自动恢复以 root `desired` 为准：服务模式下本地 `resumeKeepAliveOnLaunch` 只是提示，**伪造 resume 无效**（`desired=false` 时不启动、不 hold、不弹确认窗，清本地键并记 `resume-denied reason=desired-false`）。**quit 后不自动恢复**（服务模式；`stop`/自动停止/`mode plugged` 之后同理，升级/安装未获 root 接续亦然）；`status` 的 `gate_desired=yes|no|unknown` 是判读口；`desired` 读取失败时 fail-closed（记 `resume-deferred reason=desired-unknown`，不自动启动）。**`.resume` 决策带票据（绑定 decision/mode/路径/desired），真正 hold 前再读一次 daemon `state.desired`，非 true 不 hold**；`allowPlugged` 后改 `battery` 被拒并回滚清 resume 键；回退路径不转成服务路径无确认 hold；2.5 秒重试每次重新评估 desired/mode（C-2）。升级/安装由 root 仅认旧 state 有效且 `desired=true` 且 `gate_owned=true` 才接续自动恢复（其余场景不自动恢复并删本地键，见上）。回退模式沿用本地键旧行为（升级后本地键被删，同样不自动恢复）。

    **该停**
    - 不问「懂了吗/明白吗」——理解无法观测，用读数代替理解感

    ## 时刻三·问到才讲（按问的深度给，不提前）
    - 原理：掌闸服务是 root 守护进程，只接受 ClamAwake 本体（CDHash 锁定）发来的 hold/release/state——测试副本改 bundle id 后重签，CDHash 不同，生产 daemon 也会拒绝它；连接即租约，连接断=租约释放=闸自动撤；`desired` 是 root 掌管的自动恢复授权，本地默认值不能伪造。回退模式是 0.3.11 的管理员密码路径。
    - 两拍与确认窗：预告只写标记不执行；第二拍才执行；服务模式弹出 App 内确认窗（允许/取消，120 秒超时=取消）；回退模式弹系统管理员密码窗。
    - 自动恢复授权细节：`desired=true` 只在显式 hold（确认窗允许/菜单开启/已核 desired 的恢复或重连）后成立；显式 release（stop/quit/自动停止/mode plugged/引擎收尾/卸载前）会把它置 false；崩溃/断连/daemon 重启/开机对账不清 desired。换装/安装由 root 事务自行读旧 root state 与实际 pmset：仅当旧 state 有效且 `desired=true` 且 `gate_owned=true` 才写 `resume_desired=1` 并自动恢复 battery 保活；旧 0.3.11 首次升级、plugged 保活、残留闸、App 未运行、state 损坏 → `resume_desired=0`，不自动恢复、`install.sh` 删除本地 resume 键，需手动开启（菜单或 CLI 两拍+确认窗；评审 I-2）。
    - 卸载/回退：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」，或 `sh install.sh --uninstall`（两拍 + 一次管理员授权）；卸载后自动回退管理员密码授权（`gate_service=not_installed`），电池档开关重新需要管理员密码。卸载前先停保活；卸载 App 拖废纸篓不会删服务文件，先卸载服务。
    - 服务不可用/不匹配：`gate_service=unavailable`（有 pin 但服务不可达/被拒/被 bootout，或改内容/Info.plist 未重签导致 SecCode 校验失败、换构建重签后 CDHash 不匹配）或 `mismatch`（协议版本不等）时自动回退管理员密码路径（入口探测对 unavailable 会短重试一次，总 ≤ ~1.15 秒）；菜单「修复掌闸服务（重新授权）…」重钉即可；`not_installed` 时菜单给安装入口。已持租约后服务失联：App 4 秒内重连（须 `gate_desired=yes`），失败则回滚保活/撤闸并记 `gate-lease-lost action=rollback`。
    - 代价：电池档合盖期间耗电；插电档电池上合盖会睡
    - 撤销：随时「停掉」→ stop；取消自启 login off
    - 诊断：为什么还是睡了 → `vd-engine doctor` 看 lid_sleep，再读 status 的 mode/power/gate_*；服务日志 `/Library/Logs/ClamAwakeGate/gate.log`；状态 `/Library/Application Support/ClamAwakeGate/state.plist`（desired/gate_owned）
    - 自动停止细节：电量阈值默认 20%、仅用电池时、可配 5–95；热压力 serious/critical 停（可 `thermal-stop off` 关）；倒计时默认关、1–1440 分钟、每次进入运行从 0 起算（app 重启/恢复也重新起算）、运行中改时长从头计时、改电量/热规则不重置倒计时
    - 测试环境变量门禁：全部 `CLAMAWAKE_TEST_*`（共 12 个：PORT/SLEEP_GUARD/LOG_DIR/BATTERY_PERCENT/ON_BATTERY/THERMAL/ENGINE_PATH/ENGINE_FAKE_RUNNING/GATE_*）仅在**测试签名副本**生效——四条件同时成立：`CLAMAWAKE_TEST_PORT` 已设、`Bundle.main.bundleIdentifier` 非 nil 且 ≠ 生产 id、**本进程代码签名 identifier == bundle id 且 ≠ 生产 id**（symlink/裸路径启动真构建、改 Info.plist 不重签都不生效，bundle id 为 nil 也不是测试实例；评审 C-1）。生产安装环境不要设置这些变量。自动化集成用假引擎 stub（`CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` + `CLAMAWAKE_TEST_ENGINE_PATH`），不启动真实 `vd-engine`、不建虚拟屏。

    ## 失败退路
    - start 后 phase=failed：读 error 行，重试一次仍败跑 doctor
    - 退出码 5（授权预告）：不是成功也不是失败——按上面「两拍」转达用户后重跑；超过 5 分钟重跑=预告过期，会重新出预告
    - 第二拍返回的是快照、不是结果：`gate_pending=confirm` 表示确认窗在等用户点击；`gate_pending=apply` 表示密码窗/RPC/落闸/重连在途。**飞行中不要抢读终态**——等 `gate_pending=` 空后再读 `gate_last_result` 与 `protecting`/`sleep_guard`/`gate_lease`/`mode`（0.3.11 实弹：抢读把已成功的撤闸误读成未发生）。
    - 用户点「取消」/不点（120 秒超时）：开启类回滚到未开启（`phase=stopped`、`resumeKeepAliveOnLaunch=false`），想开再走一次 start（重新两拍）；关闭类/`mode`/`quit` 保持原状；`gate_last_result=cancelled` 报「用户取消/未操作，未改动」，`timeout` 报「确认窗超时，未改动」。回退模式 quit 取消仍退出。**重连期间**的 CLI `stop`/`mode`/`quit` 确认被取消：重连继续恢复租约/保护（`gate_pending=apply` 不卡死），只有允许后实际撤闸/换档/退出才取消重连（评审 I-1）。
    - 确认窗在 App 后台没看到：提示用户看屏幕/菜单栏；不要反复重跑第二拍；`gate_pending=confirm` 可观测，超时后 `gate_last_result=timeout`。
    - 开启时授权/确认被取消：保活不会开启（回到关闭态）——想开再 start；插电档零授权随时可用
    - start 被预检拦下：`phase=stopped` 且 `last_auto_stop=battery|thermal`（日志 `start-blocked`）——当前电量已 ≤ 阈值（仅用电池时）或热压力已 serious，不建屏、不弹授权/确认、清两拍预告标记；接电/降温或关掉对应规则后再 start。预检拒开**不写也不清** `resumeKeepAliveOnLaunch`（原为 true 则保留，下次启动条件满足时再尝试恢复；服务模式还须 `desired=true`）
    - 服务模式 hold/release 失败：不回退弹密码窗（已进入服务 RPC，入口探测为 ready）；开启失败回滚保活、关闭失败保持原状、自动停止失败记 `auto-release-failed` 并重试 1 次、仍失败则菜单显示残留警告（用「恢复系统睡眠默认」或下次 stop 收）。下次操作入口探测到服务不可用会自动回退管理员密码路径。
    - 服务失联回滚：`protecting=no`、`gate_lease=none`、`gate_last_result=failed`、`resumeKeepAliveOnLaunch=false`、`shell.log` 有 `gate-lease-lost action=rollback`；修好服务（菜单「修复掌闸服务（重新授权）…」）后重新 `start`（两拍）。
    - 自动恢复没发生：先看 `gate_desired`（`no`=上次已显式关闭/quit/自动停止/mode plugged，或刚升级/安装而 root 未确认自动恢复——旧 0.3.11 首次升级、plugged、残留闸、App 未运行、state 损坏 → `resume_desired=0`、本地 resume 键已删，需手动开启；`unknown`=desired 读不到，`resume-deferred` fail-closed）；本地 resume 键只是提示，伪造无效（`resume-denied`）。
    - 环境 unsupported（私有类缺失）：这台机器不支持，如实报，不换机器强试

    ## 验收（产品对智能体的期待）
    用户全程只说需求与回答，没有一句操作指令；你对用户说的话不超过本说明书最小集。

    这份材料随时跑 `ClamAwake readme` 重取；退出码、stdout 约定等完整契约见仓库 README 的「For AI agents」节：https://github.com/zhangweijian97/ClamAwake#for-ai-agents
    """

    static func print_() {
        print(text)
    }
}
