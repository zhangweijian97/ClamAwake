import Foundation

// ClamAwake 智能体版 README（readme 命令输出，goal-bf4501 to A 通道）——产品给智能体的课：三时刻三件套+失败退路+验收。
// 转达比理解便宜：材料具体到句，怎么组织语言归 agent。文案改动须同步 SKILL.md 与 README agent 节（teach test 检漂移）。
enum AgentReadme {
    static let text = """
    # ClamAwake 智能体说明书

    > 这份说明书教你把 ClamAwake 装好、开好、收好——以及哪些话该对用户说、哪些不许说。
    > 材料与边界在这里，怎么组织语言归你。缺材料时宁可少说，不编造。

    ## 时刻一·开启前

    **该说（最小集）**
    - 一句预期：「装好之后合盖，机器继续跑，屏幕不亮。」
    - 授权预告（仅电池档）：「电池档开关时会各弹一次管理员授权，弹窗出现时请输入密码——允许才生效，不允许就维持原样（该开没开、该关没关）。」
    - 自动停止一句（可选）：「默认电量降到 20%（用电池时）或设备过热会自动停止；需要限时可说时长，默认不限时。」

    **该做（命令与读数，按序）**
    - 装（一条命令，用户零点击）：`curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh`
    - 先判档再开（顺序重要——start 用当前档位，不判情境）：按用户原话与 `status` 的 `power` 读数选档，`mode plugged|battery` 切好档**再** `start --wait`。插电跑任务→`mode plugged`（零授权）；用户明说电池上也要保→`mode battery`（需授权，先转达授权预告）。原话未提电池且当前插电→先 plugged，并告知一句：「以后电池上也要保的话说一声，会需要一次授权。」
    - 授权两拍（电池档开关必读）：`start`/`stop` 若将弹授权窗，**首跑不执行、不弹窗**——输出 `needs_user_auth=yes` 与 `prompt_text=`，退出码 5。先把 `prompt_text` 里的原话转达用户，等他说准备好，再重跑同一条命令（5 分钟内有效）——第二拍才真正弹窗。跳过转达直接重跑=预告失效，用户会被突然的弹窗打断。
    - 自动停止（默认开，不弹窗、不进两拍）：电量 ≤20%（仅用电池）、热压力 serious 及以上会自动停；要限时跑就 `countdown 15|30|60|<分钟>` 再 `start`（默认不限时）。读 `status` 的 `battery_stop`/`thermal_stop`/`countdown`/`last_auto_stop`；改规则用 `battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1-1440>`。
    - 验：同路径 `status`，读 `protecting=yes`（读数，不是感觉）；`countdown_remaining` 是剩余秒数（仅运行中且有倒计时），`last_auto_stop` 是空或 battery/thermal/countdown

    **该停（禁言单）**
    - 不铺原理：虚拟屏、caffeinate、pmset、引擎进程——问到才讲
    - 不问操作问题：怎么装、在哪个菜单、选哪个档位——按上面规则判
    - 不替用户宣布「已生效」：合盖效果只有合盖能确认。说「组件已就绪，请合盖确认」

    ## 时刻二·开启后

    **该说**
    - 结果怎么报：「组件已就绪，合盖效果请合上盖子确认」（支撑读数：protecting=yes）
    - 收尾约定：你开的保活由你关——任务结束或用户说「不用了」→ `stop`。保活运行中手动 `stop`（电池档）会弹授权窗：输密码 = 关干净（读数 `protecting=no` 且 `sleep_guard=off`）；点不允许 = 关闭没有发生，保活还在跑（`protecting=yes`），想关再 `stop` 一次并请用户输密码。若已是自动停止后的电池档残留（`protecting=no` 且 `sleep_guard=on`）：再 `stop` 只是撤闸；点不允许 = 闸仍在、保活仍是停的（不要报成「保活还在跑」）。
    - 自动停止怎么报：状态变 `protecting=no`，`last_auto_stop=battery|thermal|countdown`，事件日志在 `~/Library/Logs/ClamAwake/shell.log`（auto-stop 行）。**电池档自动停止不自动撤系统级禁睡**：`sleep_guard=on` 时机器仍不睡；请用户在场时点菜单栏「恢复系统睡眠默认」并输密码（或下次 `stop` 时撤）。低电量阈值在电池档不是防过放保护。

    **该停**
    - 不问「懂了吗/明白吗」——理解无法观测，用读数代替理解感

    ## 时刻三·问到才讲（按问的深度给，不提前）
    - 代价：电池档合盖期间耗电；插电档电池上合盖会睡
    - 原理：pmset 是系统级禁令（强、持久、要授权）；caffeinate 是进程级断言（轻、随进程生灭）
    - 撤销：随时「停掉」→ stop；取消自启 login off
    - 诊断：为什么还是睡了 → `vd-engine doctor` 看 lid_sleep，再读 status 的 mode/power
    - 自动停止细节：电量阈值默认 20%、仅用电池时、可配 5–95；热压力 serious/critical 停（可 `thermal-stop off` 关）；倒计时默认关、1–1440 分钟、每次进入运行从 0 起算（app 重启/恢复也重新起算）、运行中改时长从头计时、改电量/热规则不重置倒计时

    ## 失败退路
    - start 后 phase=failed：读 error 行，重试一次仍败跑 doctor
    - 退出码 5（授权预告）：不是成功也不是失败——按上面「授权两拍」转达用户后重跑；超过 5 分钟重跑=预告过期，会重新出预告
    - 授权飞行中的 status 是快照：第二拍返回时撤闸/补闸弹窗还在等用户输密码，此刻的 status 是飞行前旧值（「进行中」不是「没做」）——输完密码落定后重跑 `status`，以 `protecting`/`sleep_guard` 终态行判读（2026-11-23 实弹：抢读把已成功的撤闸误读成未发生）
    - 开启时授权弹窗被取消：保活不会开启（回到关闭态，维持原样）——想开再 start 一次并请用户输密码；插电档零授权随时可用
    - start 被预检拦下：`phase=stopped` 且 `last_auto_stop=battery|thermal`（日志 `start-blocked`）——当前电量已 ≤ 阈值（仅用电池时）或热压力已 serious，不建屏、不弹授权、不保留两拍预告标记；接电/降温或关掉对应规则后再 start。预检拒开会保留 `resumeKeepAliveOnLaunch`（下次启动条件满足时仍会尝试恢复）
    - 环境 unsupported（私有类缺失）：这台机器不支持，如实报，不换机器强试

    ## 验收（产品对智能体的期待）
    用户全程只说需求与回答，没有一句操作指令；你对用户说的话不超过本说明书最小集。

    这份材料随时跑 `ClamAwake readme` 重取；退出码、stdout 约定等完整契约见仓库 README 的「For AI agents」节：https://github.com/zhangweijian97/ClamAwake#for-ai-agents
    """

    static func print_() {
        print(text)
    }
}
