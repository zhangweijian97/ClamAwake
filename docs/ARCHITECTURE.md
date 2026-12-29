# ClamAwake 架构说明

> 适用版本：0.4.0（2026-12-29，开关免密 B：root 掌闸服务 + 自动恢复授权收归 root state）。当前状态：代码/脚本/测试已改；**已本地换装 0.4.0（2026-12-29 15:21）、掌闸服务已安装运行**；未 push、未 tag、未发版；实机验收部分完成（B/D/G，见 [ACCEPTANCE.md](ACCEPTANCE.md) §6）。集成 e2e 与实机验收读数见 [ACCEPTANCE.md](ACCEPTANCE.md)。本文写本产品真实机制与边界：行为以源码为准（`shell/Sources/ClamAwake/`、`shell/Sources/ClamAwakeGateCore/`、`shell/Sources/ClamAwakeGateService/`、`shell/Sources/ClamAwakeGate/`、`src/vd-engine.swift`、`shell/Resources/Gate/gate-service.sh`、`scripts/`）。分发见 [DISTRIBUTION.md](DISTRIBUTION.md)，安全边界见 [SECURITY.md](../SECURITY.md)。

## 1. 产品分工：各管一件事

- **虚拟屏（`vd-engine`）= 熄屏件**：给系统挂一块虚拟显示器并镜像内屏，合盖后由它承接显示，内屏熄灭但视觉采集仍有画面；它不负责防睡。
- **`caffeinate -d -s` = 断言**：进程级显示/系统断言，随进程生灭、零授权；实测挡不住合盖路径。
- **`pmset -a disablesleep 1` = 闸**：系统级禁睡策略，强、持久、跨重启。0.4.0 起闸的写入者按路径分两种：**服务模式**下唯一写入者是 root 守护进程 `com.clamawake.gate`（固定参数，App 经 NSXPC 的 hold/release 驱动）；**回退模式**下仍由 App 调 `osascript … with administrator privileges` 写 pmset（0.3.11 行为）。

菜单栏壳（`shell/`，AppKit `NSStatusItem` + `NSMenu`）是宿主与唯一控制面：同一套方法服务菜单、右键、CLI 与启动恢复。CLI 进程（同一二进制）经本机同用户 `CFMessagePort` 给 App 发命令，不直接连 daemon。

```text
CLI 进程（ClamAwake 二进制，同 App）
   │  CFMessagePort（本机同用户，现有控制通道）
   ▼
ClamAwake.app 进程（唯一控制面 / 唯一确认窗）
   │  NSXPCConnection（生产 .privileged；仅测试服务名覆盖时用用户域连接）
   │  hold / release / state（JSON）
   ▼
com.clamawake.gate（root LaunchDaemon，/Library/PrivilegedHelperTools）
   │  固定参数 /usr/bin/pmset -a disablesleep 0|1
   ▼
系统禁睡闸（pmset SleepDisabled）
```

## 2. 进程与组件

| 组件 | 位置 | 职责 |
|---|---|---|
| `ClamAwake`（同一二进制：GUI / CLI） | `/Applications/ClamAwake.app/Contents/MacOS/ClamAwake` | 保活状态机（`EngineController.Phase`：`stopped`/`starting`/`running(displayID)`/`failed`）、控制端口、登录项；新增 `GateController` 统一管闸：实际闸读数（`pmset -g`）、服务探测、持有/释放、确认窗、两拍判定、回退、状态字段、日志、in-app 安装/卸载的 osascript 调用 |
| `com.clamawake.gate` | `/Library/PrivilegedHelperTools/com.clamawake.gate`（root:wheel 755） | root LaunchDaemon；只做 hold/release/state；租约账本；固定参数写 pmset；断连/信号/启动对账撤闸；`gate.log` |
| `gate-service.sh` | App 内 `Contents/Resources/Gate/` | root 事务脚本：in-app 安装/重钉（`install`）、install.sh 换装（`replace`）、卸载（`uninstall`）、校验（`verify`）；被 `do shell script … with administrator privileges` 调用 |
| `pin.plist` | `/Library/Application Support/ClamAwakeGate/pin.plist`（root:wheel 644） | 记录客户/服务标识与 CDHash、协议版本/版本、安装审计；客户端与服务端各自按它验对方与自身 |
| `state.plist` | 同目录 `state.plist` | 记录 `gate_owned`（本服务是否持有闸）、`desired`（自动恢复授权，root 权威）、`updated_at`；写前日志用于崩溃/断电对账；断连/daemon 重启/开机对账不清 `desired` |
| `install.sh`（Release 资产） | 用户下载执行 | 取 DMG、两拍预告、一次管理员授权调 root 事务、恢复保活、轮询 `status`、打印 `readme`；`--uninstall` 卸载服务 |
| `ClamAwakeGateTestHost` | 仅测试构建（不入 App/DMG） | 用同一 `ClamAwakeGateService` 库起测试 Mach 服务 + 假 pmset；显式命令行参数；生产二进制不含测试钩子 |
| `vd-engine` | `/Applications/ClamAwake.app/Contents/Resources/vd-engine` | 虚拟屏引擎（0.3.9 起非 HiDPI 1800×1169、`--hold --mirror-main`）；屏的生命周期等于进程生命周期 |

- 壳用 0.4s 轮询 CoreGraphics 在线列表差集确认新屏（`kya` vendor 优先），不看引擎 stdout（`--hold` 下管道全缓冲）。
- `UserDefaults`（bundle id `com.clamawake.app`）存档位、规则、恢复意图键与两拍预告标记；服务模式的开闸授权**不在** UserDefaults 里（见 §4/§8）。
- 服务模式 App 只做 `pmset -g` 只读读取；不执行 pmset 写入。回退模式仍走 `SleepGuard.swift`（osascript 执行器 + 取消识别 + 假闸/实际读数），由 `GateController` 内部调用，不再被 StatusBarController 直接用来写闸。

## 3. 守护进程生命周期（launchd）

plist 关键键（`gate-service.sh` 生成）：

| 键 | 值 | 说明 |
|---|---|---|
| `Label` | `com.clamawake.gate` | |
| `Program` | `/Library/PrivilegedHelperTools/com.clamawake.gate` | root 属主、用户不可写 |
| `UserName` | `root` | |
| `MachServices` | `{com.clamawake.gate: true}` | NSXPC 按需拉起 |
| `RunAtLoad` | `true` | 系统启动/bootstrap 明确先跑一次 → 启动对账（不依赖「SuccessfulExit 隐含 RunAtLoad」的未证语义） |
| `KeepAlive` | `{SuccessfulExit: false}` | 非零退出（崩溃/被杀）→ launchd 重启；空闲 `exit 0` 后不重启（等 Mach 请求再拉起）；不设 `KeepAlive:true`（避免常驻） |
| `ExitTimeOut` | `10` | SIGTERM 后给撤闸留时间 |
| `ProcessType` | `Standard` | |
| `StandardOutPath` / `StandardErrorPath` | `/Library/Logs/ClamAwakeGate/stdio.log` | 崩溃输出 |
| `AssociatedBundleIdentifiers` | `[com.clamawake.app]` | 便于「登录项与扩展/后台活动」可见（不参与鉴权） |

**生命周期时序**：
1. 系统启动（`RunAtLoad=true`）或安装器 bootstrap：先跑一次 → **启动对账**（owned 的闸置 0，desired 保留）→ pin/自检（失败退 0，安全态优先）→ 建 listener → 无连接则 5s 后退出 0（退出 0 不重启；后续靠 `MachServices` 按需拉起）。
2. 客户端连接：launchd 按 Mach 需求拉起；有连接期间不退出。
3. 最后一个连接断开且 count=0 且 state 非 owned：5s 后 `exit 0`。
4. 崩溃/被 `kill -9`：launchd 重启 → 启动对账撤掉 owned 的闸（**desired 保留**）→ 等客户端重连（App 侧 4s 重连窗内、现读 desired=true 后重新 hold）。
5. SIGTERM/SIGINT（`launchctl bootout`/升级换装/系统关机）：若持有闸或 state owned → `pmset -a disablesleep 0` → 清 `gate_owned`（失败保留 owned）→ **desired 不动** → 退出 0。
6. 安装器 bootstrap 后不靠常驻进程验证：bootstrap 成功 + `launchctl print system/com.clamawake.gate` 可达即可；端到端就绪由 App `status` 的 `gate_service=ready` 判。

**为什么「开机先跑一次 + 空闲退出」而非常驻**：不为只在电池档保活时用到的闸常驻 root 进程；`RunAtLoad=true` 保证开机必做对账；`KeepAlive{SuccessfulExit:false}` 只负责崩溃重启、空闲退出 0 不重启；之后由 `MachServices` 按需拉起。

## 4. 租约模型与 desired

- **租约 = 一条已激活的 NSXPC 连接上的一次 (connection, held) 状态**。daemon 为每个连接维护 `held: Bool`；`lease_count` 为当前持有租约的连接数（上限 16 连接）。
- `hold`：本连接尚未持有 → `count += 1`；首次（`count 0→1`）需把系统闸置 1（写前日志）：先原子写 state `{gate_owned=true, desired=true}` → `pmset -a disablesleep 1` → 成功才置 held/count；失败回滚 state 到调用前值、count 不变，回复 `gate_write_failed`。本连接已持有 → 幂等成功，不再写 pmset、不增计数。
- `release`：本连接持有 → 标记未持有、`count -= 1`；若 `count == 0` → 确保闸为 0（`desired=false` 在 pmset 0 之前落盘；pmset 0 成功后清 `gate_owned=false`；失败保留 owned=true 供重试/对账）；若 `count > 0` 不动闸。**即使本连接未持租约**，只要 `count == 0` 也执行「确保关闭」（release-sweep：清残留闸 + 把 desired 置 false）；本连接未持有且 `count > 0` 则什么都不改（不误伤其他持有者）。
- **连接失效（invalidation）**：若该连接持有租约 → 等同一次 release（递减；count 归零则撤闸，**`desired` 不动**、保留 true）；否则只从连接表删除。这是「崩溃/被杀自动撤闸」的唯一机制，不依赖 App 发消息。
- **多实例**：允许多个 ClamAwake 进程（同一 CDHash）各自持有租约；任一断开只减自己的份额；最后一个释放或全部断开才撤闸。第二个实例在 count>0 时 `hold` 只增计数、不重复写 pmset。
- **无应用层心跳/超时**：进程活着但卡住时保活应继续；租约只随进程死亡（内核断连）或显式 release 结束。daemon 崩溃由 launchd 重启 + 启动对账覆盖；App 侧失联重连见 §8。
- **desired（自动恢复授权，root 权威）**：只由显式 hold/release 改变。`hold` 成功（含确认窗允许、菜单开启、已核 desired 的 resume/重连、adopt）→ true；**显式** `release` 在 count 归零（含 release-sweep）→ false；**连接失效、SIGTERM、daemon 崩溃重启、开机启动对账都不改 desired**（state 损坏/无法解析除外，按 false 安全方向）。语义：`desired=true` 表示「上一次用户显式开启的持有尚未被显式关闭」——只有这种状态允许 App 在启动/重连时自动 hold（不弹确认）；`desired=false` 时任何本地默认值都不能让它自动开闸。
- **App 侧义务**：服务模式下所有结束/关闭意图路径（stop 含无闸可撤、quit 终止含无闸可退、自动停止、mode plugged 含闸已 0、引擎收尾、重连回滚、菜单残留清理、卸载前）一律发一次显式 release（source=…）——它不改闸（已 0）也不弹确认窗，只把 desired 置 false，保证「保活已结束」不会给之后的自动恢复留通行证。
- **独占声明**：本服务把 `pmset -a disablesleep` 当独占资源（hold 即使别处已置 1 也接管所有权，release 归零即使原本是别处设的也置 0）。**不要同时用 LidKeep 或手工 pmset 改写同一开关**；同时用导致的互相覆盖不在本期处理。

**写前日志不变量**：`pmset 1` 之前 state 必为 `{gate_owned=true, desired=true}`；`pmset 0` 成功之后才清 `gate_owned=false`，而 `desired=false` 在 pmset 0 之前落盘（即使 pmset 0 失败也不会被自动重开）。由此覆盖任意崩溃点。

## 5. XPC 协议、身份校验与错误码

共享库 `ClamAwakeGateCore`（App 与 daemon 都依赖）：

```swift
@objc public protocol ClamAwakeGateXPC {
    // request = JSON(GateRequest)；reply = JSON(GateReply)
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}
```

```json
// GateRequest
{ "protocol_version": 1, "op": "hold" | "release" | "state", "reason": "cli:start" }

// GateReply（所有字段恒定出现；缺字段客户端按错误处理）
{ "protocol_version": 1, "service_version": "0.4.0", "ok": true, "error_code": "",
  "message": "", "lease_held": true, "lease_count": 1, "gate_on": true,
  "gate_owned": true, "desired": true, "gate_cleared": false }
```

- 仅三个 op；**没有任何「执行命令/传 pmset 参数」的入口**；pmset 参数写死在 daemon 代码里（`["-a","disablesleep","1"]` / `["-a","disablesleep","0"]` / 读取用 `["-g"]`）。
- 客户端发 `reason` 仅用于日志（编码时截断到 120 字符，如 `cli:start`、`menu:quit`、`auto:countdown`、`resume`、`maintenance`）；daemon 校验 ≤160 并只做日志转义，绝不参与命令构造。
- 请求体 > 4 KiB、JSON 解码失败、op 不在枚举、reason 超长 → 回复 `bad_request`（不崩溃）；协议版本不等 → `unsupported_protocol`（带自己的协议/版本）；未知 JSON 字段忽略（前向兼容）。
- 全部请求、断连、信号、空闲定时器串行到同一 `DispatchQueue`；连接 invalidation 后其后续消息一律不授租约。
- **身份校验（ad-hoc + Hardened Runtime + CDHash）**：daemon 启动读 pin 校验格式（identifier 正则、cdhash `^[0-9a-f]{40}$`、协议版本=1），不合法记 `pin-invalid` 后退出 0；listener 级 `setConnectionCodeSigningRequirement("identifier \"com.clamawake.app\" and cdhash H\"<client_cdhash>\"")` + delegate 内 Security.framework 同等校验兜底；delegate 另查 `effectiveUserIdentifier != 0` 与连接数上限 16；客户端侧同样用 pin 的 `daemon_identifier/daemon_cdhash` 验收服务；daemon 自检自身 CDHash == `pin.daemon_cdhash`（失败记 `self-check-failed`，退 0）。Hardened Runtime 同时挡住向 App/daemon 注入 dylib 的常见路径。
- **不钉路径与机制边界**：同一 CDHash 的 ClamAwake 副本即「本体」；**改 Info.plist/内容不重签不会改变 CDHash，被拒来自 SecCode 有效性/资源封条校验失败；重签或换构建才改变 CDHash/签名 → pin 不匹配被拒**。同一构建复制/移动到别处（含 symlink 启动）仍被准入（不钉路径的设计取舍），但 symlink/裸路径下 `Bundle.main.bundleIdentifier == nil`，**测试钩子门禁不生效**（评审 C-1）。重钉 = 一次管理员授权。
- **信任边界与 ad-hoc 残余风险**见 [SECURITY.md](../SECURITY.md)（同级用户进程仍可驱动本体但改闸受两拍+确认窗约束、测试钩子仅测试签名副本生效；关闭方向是安全方向；伪造 resume 已封堵；ad-hoc 授权无法密码学绑定载荷；in-app 安装/修复/卸载经管理员授权执行用户可写 App 内脚本的残余风险与 root 暂存/复验/内联卸载纵深防御）。

| error_code | 触发 | 客户端处理 |
|---|---|---|
| `bad_request` | JSON/op/长度非法、连接已死迟到 | 视为失败（`failed`），记日志 |
| `unsupported_protocol` | 协议版本不等 | 判 `mismatch`，回退 `gate_service=mismatch` |
| `gate_write_failed` | pmset 1 失败/超时 | hold 失败 → 按流程回滚开启；service 标 `unavailable` 供下次入口回退 |
| `gate_clear_failed` | pmset 0 失败 | release 失败 → 按流程（关闭不生效 / 自动停止记告警并重试 1 次）；state 保留 owned 待 daemon 重启/再次 release 对账 |
| `internal` | 其它（磁盘/日志异常） | 同失败 |

## 6. 两档与授权模型

| 档位（`mode`） | 菜单文案 | 实际防睡件 | 服务模式授权 | 回退模式授权 |
|---|---|---|---|---|
| `battery`（默认） | `ready` 时「任何情况都不睡（开关免密）」，否则「任何情况都不睡（开关时需授权）」 | 虚拟屏 + 断言 + pmset 闸（随保活生灭） | CLI 两拍 + App 内确认窗（点允许，无需密码）；菜单点击直接 hold/release（不弹确认窗） | 两拍 + 系统管理员密码窗（闸已是目标值时免弹）；`quit` 撤闸也弹 |
| `plugged` | 只在充电时不睡 | 虚拟屏 + 断言（无闸） | 全程零授权；电池上合盖会睡，菜单给护栏警告与一键换电池档 | 同左 |

- **入口路径选择（唯一回退点）**：每次闸操作开始（以及 `status`、两拍首拍判定）先 `probe()`：`.ready` → 服务路径；`.notInstalled` / `.unavailable` / `.mismatch` → osascript 回退（0.3.11 行为：实际闸已是目标值则 no-op；否则弹系统管理员密码窗；取消→不修改）。`probe()` 对 `.unavailable` 短重试一次（每次 ≤0.5s，总 ≤ ~1.15s；评审 M-3/R14），降低 daemon 空闲退出后冷启动的误回退。已进入服务 RPC 后失败**不回退弹窗**（记 `failed`，下次入口再回退），避免无人值守突然弹密码窗或留下半开启。
- **两拍授权预告**：CLI 中会改闸的 `start`/`stop`/`toggle`/`mode battery`/`mode plugged`/`quit` 若会弹窗/确认窗，首跑只返回 `needs_user_auth=yes` + `prompt_text=`、退出码 5，5 分钟内重跑同一命令才执行；标记键 `authAnnouncedAt`/`authAnnouncedAction`（int 秒）**均须存在且 `authAnnouncedAction` 精确等于该 request 字符串；缺失 action 视为未预告（无通配，评审 M-2）**。闸已是目标值不进两拍。预检会拒开的 `start` 不进两拍，且清掉旧预告标记（条件恢复后必须重新从 exit 5 开始）。**`mode` 与 `quit` 凡改闸也已纳入两拍**。`toggle` 的真实 CLI 路径保留 `requestText=toggle`（确认窗文案与 `gate-confirm` 日志 `source=toggle`；评审 M-1）。
- **服务路径确认规则**：`source` 是 CLI（第二拍）→ 需要 App 内确认窗（`GateConfirmDialog`：NSAlert 允许/取消，120 秒超时=取消；`NSApp.activate` + `.floating` 置前；单窗替换=旧请求以 cancelled 结束、新请求入队；允许后执行前复验前置条件，含 `preflightOK`——评审 M-5；hold 失败回复会更新 `gate_desired`）。`source` 是菜单/右键/自动停止/启动恢复/退出收尾/引擎失联/安装后 adopt → 不弹确认窗，直接 hold/release。回退路径：CLI 第二拍已由两拍预告覆盖，直接走 osascript（系统密码窗即授权）；菜单/自动/恢复同 0.3.11。
- **取消/超时语义**（对齐 0.3.11 并修掉 `mode` 取消后的半状态）：开启类回滚保活（`phase=stopped`、`resumeKeepAliveOnLaunch=false`；若在途期间已切到 plugged 则不回滚）；关闭类保持原状（运行中继续；残留态仍停）；`mode` 整个换档不生效；`quit` 服务模式不退出、回退模式照旧退出（0.3.11 行为）。**重连期间**的 CLI `stop`/`mode`/`quit` 确认被取消：不终止重连（重连继续恢复租约/保护，`gate_pending=apply` 不卡死；评审 I-1）；只有确认允许后实际撤闸/换档/退出才取消重连。`quit` 服务模式允许后 release 落定才终止；release 失败/超时（≤3s）→ invalidate 连接（daemon 断连即释放）→ 仍退出，不让退出挂死。
- **确认窗程序化取消**：状态变化（stop、auto-stop、mode 切换、quit 收尾）若使 pending 确认失效 → 先以 cancelled 结束，再执行该动作。确认窗期间 `status` 的 `gate_pending=confirm`；允许后执行 RPC 期间 `gate_pending=apply`；落定后空。
- **保留的既有语义**：开启前预检拒开（不建屏、不弹窗/不进两拍、写 `last_auto_stop` 与 `start-blocked` 日志、清两拍标记、保留 resume 意图）；运行中 `start` 幂等空操作；`start --wait` 等待 `phase != starting`（不等点击；第二拍最多等约 2s 让确认/授权状态挂上再返回快照）；自动停止判定顺序与 5s 轮询；倒计时/阈值/热压力规则不变；`last_auto_stop` 双义不变；CLI 退出码体系不变（0/1/2/3/5；install.sh 另有 4）。

## 7. 开启、停止、补闸、撤闸与残留（双态）

### 7.1 开启（`startKeepAlive`，菜单/右键/CLI/启动恢复共用）

0. **幂等空操作**：保活已 `running`/`starting`（`keepAliveOn`）时直接返回——不跑预检、不清 `lastAutoStop`、不发通知、不写日志。
1. 清空内存里的 `lastAutoStop` / `lastStopWasPreflight`；对当前读数做**开启前预检**（只看热压力与电量，倒计时不参与）。命中则拒开：不建屏、不弹授权/确认，写 `last_auto_stop` 与 `lastStopWasPreflight=true`、`ControlAuth.consume()` 清两拍标记、日志 `start-blocked reason=<reason> <读数>`、best-effort 通知，返回；保留既有 `resumeKeepAliveOnLaunch`。
2. `engine.start()`：spawn `caffeinate` + 引擎，phase `starting` → 轮询得新屏后 `running`。同时写 `resumeKeepAliveOnLaunch=true`（服务模式仅是提示；真授权在 root state）。
3. 进入 `running` 沿：先核对 `engine.isProtecting`；电池档且闸未到位（服务模式 `!leaseHeld`；回退模式 `!actualGate`）→ 补闸：服务模式经 XPC `hold`（CLI 来源先确认窗；菜单/恢复直接）；回退模式 osascript。被拒/写入失败 → `finishStop` 回滚整个开启（授权飞行期间已切到 `plugged` 则不回滚），服务模式 hold 失败时 desired 随 state 回滚不变，且回复里的 `desired` 会更新 `gate_desired`（评审 M-5）。随后启动自动停止监控（起倒计时、5s 轮询、立刻评估一次）。

### 7.2 手动停止（`requestStop`，原子）

- 运行中：服务模式 `needRelease = leaseHeld || actualGate || applying || confirming` → 走 release（CLI 确认窗 / 菜单直接）；回退模式 `actualGate || isApplying` → 走 osascript。撤闸成立 → `finishStop`（停引擎、清 resume 键、图标落回）。服务模式结束时一律发显式 release / release-sweep 清 desired。
- **取消语义分两种状态**：① 保活在运行中手动 `stop`、撤闸被取消/失败 → **关闭整体未发生**（保活继续 `protecting=yes`、`sleep_guard=on`、服务模式 `gate_lease=held`、resume 键不动）；② 自动停止后的残留态（`protecting=no` 且 `sleep_guard=on`）再 `stop` → 只是撤闸，取消 = 闸仍在、保活仍是停的（`protecting=no`），不要报成「保活还在跑」。
- 无闸可撤（服务模式：`!leaseHeld && !actualGate && !applying && !confirming`；回退：`!actualGate && !isApplying`）→ 不进两拍、直接 stop；服务模式仍发 release-sweep 清 desired（不弹窗、不改闸）。

### 7.3 自动停止（详见 §10）

- **服务模式**：`performAutoStop` 先取消确认/重连，再停引擎、清 resume 键，然后 `performAutoStopRelease` → 服务 ready 时发 release（即使未持租约，count=0 时确保闸 off 且 desired=false；不弹窗）；失败记 `auto-release-failed` 并重试 1 次（间隔 0.5s），仍失败则菜单显示残留警告并保留 owned 待对账。**结果：闸 off、desired=false、无残留、下次启动不自动恢复。**
- **回退模式**：保留 0.3.11 边界——不调用 release、不弹撤闸授权窗，电池档闸可能残留为 `sleep_guard=on`，由菜单出口或下次手动 stop/quit 收。
- **已知极端窗口（回退模式）**：电池档补闸授权提示在途时触发自动停止，用户稍后允许 → 引擎已停、闸落为残留（`protecting=no` 且 `sleep_guard=on`），按「不自动撤闸」边界记录，由菜单出口/下次 stop 收。

### 7.4 退出（quit / SIGINT / SIGTERM）

- **服务模式**：CLI `quit` 需 release 时走两拍 + 确认窗；取消/超时 → 不退出、保活与闸不变。允许/菜单退出/信号退出进入 `prepareForTermination`：先取消当前确认窗；服务 ready 且持租约/闸在 → release（`source=.termination`）落定后回话退出；无闸可退 → 仍发 release-sweep 清 desired；release 失败/超时 → invalidate 租约连接（daemon 断连即释放）后仍退出。**退出成功 desired=false → 下次启动不自动恢复**（本地 resume 键残留也会被启动门清掉）。
- **回退模式**：走 0.3.11 旧终止链——`setEnabled(false, whenDone:)` 撤闸，**用户取消撤闸也照退**，残留留给菜单出口；退出收尾不清 `resumeKeepAliveOnLaunch`。
- CLI `quit` 的 terminate 必须排到 `RunLoop.main.perform`（不能排主队列：`.terminateLater` 的嵌套等待会饿死主队列上的 reply，0.3.10 修复）；SIGINT/SIGTERM 走 `beginTermination` + 停引擎 + `NSApp.terminate`，全局队列 10s 后 `exit(0)` 兜底；两信号同到只走一次。

### 7.5 残留态与出口

- `sleep_guard=on` 而保活已停（回退模式的自动停止、撤闸被取消、启动失败、SIGKILL/崩溃/断电；服务模式下只剩 release 失败/对账失败等异常）：菜单在 `keepAliveMode == plugged || !keepAliveOn` 时显示「⚠ 系统级禁睡仍开着（合盖不睡但屏幕会亮着）」+「恢复系统睡眠默认」出口。服务模式下该出口发 release（确保闸 0 并清 desired，不弹确认）；回退模式走 osascript 授权弹窗。
- **服务模式**的崩溃/被杀/断电自愈由 daemon 的断连释放、启动对账与开机 `RunAtLoad` 承担（见 §4、§8、§10）；**回退模式没有自愈**，菜单出口/下次 stop/手工急救是唯一清理途径。

## 8. 启动恢复、重连、维护窗口与 desired

### 8.1 启动恢复判定（`resumeKeepAliveIfNeeded`，服务模式）

- 本地 `resumeKeepAliveOnLaunch == false` → 不自动恢复（沿用）。
- 本地为 true、`probe()` 为 `.ready` → **现读 `state`**（不复用缓存）；**评估结果签发 `resumeTicket`（绑定 decision/mode/路径/desired，评审 C-2）**：
  - `desired == true`：按本地模式恢复——battery → source=.resume 自动 start、进入 running 后 hold（**不弹确认窗**；resume 已由 root desired 授权）；plugged → 只恢复保活（不涉闸、无 hold）。
  - `desired == false`：**不启动、不 hold、不弹确认窗**。若本地 `keepAliveMode == .battery` → 清本地 `resumeKeepAliveOnLaunch=false`，记 `resume-denied reason=desired-false`；若本地是 plugged（不写闸、无租约）→ 沿用本地键行为恢复 plugged 保活（不涉闸、不构成静默开闸；不清键）。
  - `state` 读取失败/超时（`daemonDesired == nil`）→ **fail-closed**：不自动启动、不弹密码窗、不静默 hold；保留本地键（下次启动再试），记 `resume-deferred reason=desired-unknown`；手动 start/stop 照常可用。
- **`.resume` 进入 running 后的授权门（评审 C-2）**：票据必须与评估时的 mode/路径一致；服务路径只接受「ready + allowBattery + battery + desired=true」，且 `applyHoldViaService(source=.resume)` **在真正发 hold 前再读一次 daemon `state.desired`，非 true 一律不 hold（fail-closed）**；`allowPlugged` 后改 `battery` → 拒绝并回滚清 resume 键；回退票据（battery）即使此刻 probe 已 ready 也只走回退 osascript（管理员密码窗），**绝不转成服务路径无确认 hold**；2.5s 重试每次重新 `evaluateResume`（重读 desired 与 mode）。
- 本地为 true、`probe()` 非 `.ready` → **回退模式沿用 0.3.11**：resume 启动保活，电池档走 osascript 管理员密码窗（用户在场才开闸，非静默），plugged 不涉闸。
- **语义补充**：服务模式下 `quit`、手动 `stop`、自动停止、`mode plugged`、引擎收尾的显式 release 都会把 desired 置 false——**quit 后重启 App 不再自动恢复**（旧 0.3.11 会；本地 resume 键在下次启动时被清），需用户手动开启（菜单/两拍 CLI）。**升级/安装**：root 只在旧 root state 有效且 `desired=true` 且 `gate_owned=true` 时接续 `resume_desired=1`（见 §8.3）；否则 `resume_desired=0`，`install.sh` 删除本地 resume 键、不自动恢复（旧 0.3.11 首次升级、plugged、残留闸、App 未运行均如此，需手动开启）。

### 8.2 已持租约后失联（daemon 崩溃 / 被 bootout / 升级换装）

1. 连接失效回调（`invalidationHandler` 与 `interruptionHandler` 同走 `leaseConnectionInvalidated`——daemon 被 `kill -9` 后 launchd 快速重启时可能只触发 interruption、不触发 invalidation；两者都视为租约失效）：`leaseHeld=false`、`applying=true`；若 `leaseWanted` 为真 → 进入重连循环（5 次，间隔 0.25/0.5/0.75/1.0/1.5s，总约 4s）：每次 probe + **现读 state**；仅当 `desired == true` 才重发 hold；成功后 `leaseHeld=true`、`applying=false`、`lastResult=.applied`、记 `gate-lease-restored`，保活继续（不通知用户）。若 state 回 `desired == false`（授权已被显式撤销）→ 视为重连失败（不 hold）。
2. 重连失败（含 desired=false / 服务 4s 内不可达）：若仍 `leaseWanted` → **回滚保活**：`finishStop()`（停引擎、清 resume 键），并**尽力发一次显式 release**（服务可达 → 确保闸 0 且 desired=false；不可达 → 记日志，desired 保留上次授权值，待下次显式操作/对账）、记 `gate-lease-lost action=rollback`、`lastResult=.failed`、best-effort 通知「掌闸服务不可用，已停止保活并恢复系统睡眠」；若已不 `leaseWanted`（期间用户 stop/自动停止）→ 只清理，不再 hold。
3. **重连期间**若用户 stop/自动停止/quit：**CLI 来源在确认窗打开前不取消重连**——用户取消/超时后重连继续（恢复租约/保护，`gate_pending=apply` 不卡死；评审 I-1）；只有确认允许后实际撤闸/换档/退出（或菜单/自动停止等直接执行来源）才取消重连；若允许后操作失败导致仍 battery 在保活且无租约/无闸，会重新进入重连（`restoreReconnectIfNeeded`）。
4. **维护窗口**（in-app 安装/修复服务）：置 `maintenance=true`，抑制回滚；root 脚本 bootout→bootstrap 完成、探测 ready 后：若 `leaseWanted` 且未持有 → 现读 state 后立即 hold（source=.maintenance；desired 已 true 则直接重连；desired=false 但保护仍在——如首次 in-app 安装前走 osascript 闸——hold 完成接管并把 desired 置 true，该保护是用户此前已开启的）；hold 失败 → 若 `actualGate` 仍为 on（回退路径的闸未丢）继续运行，否则回滚保活（并尽力 release 清 desired）。维护窗口结束清标记。**评审 I-4 后**：in-app 安装/替换在保护中也会按实际 `SleepDisabled=1` 或旧 state owned 先 `pmset 0` 清残留闸，再安装并 adopt 重新 hold（旧 §6.5「闸不中断」→ 短暂停止；安全方向，复评 Minor-4 已登记；不再传 `--was-gate-on`）。

### 8.3 换装 / 安装时 desired 的接续（root 事务）

- **root 自行决定 `resume_desired`（评审 I-2；`--was-gate-on`/`--desired`/`--resume-desired` 退役为兼容参数，校验取值后忽略）**：`gate-service.sh` 的 `install`/`replace` 自己读旧 root `state.plist` 与实际 `pmset`：`resume_desired=1` 仅当**旧 state 有效（`gate_owned`/`desired` 均可解析）且 `desired=true` 且 `gate_owned=true`**（存在经授权的活跃闸持有）；旧 0.3.11 首次升级（无 state）、残留闸、仅 plugged 保活、App 未运行、state 损坏 → `resume_desired=0`。旧 state 的 desired 不盲继承；`install.sh` 只采信 root 输出的 `resume_desired=0|1`。
- **撤闸/清理（评审 I-4）**：`install`/`replace` 的 `need_clear` 含**实际 `pmset` 读数 `SleepDisabled=1`** 或旧 `state.gate_owned=true`（含 state 损坏→owned）→ 先 `pmset 0` 并核对；`verify_installation` 核对实际 `SleepDisabled=0`（期望 0）；`uninstall` 也核对 0。
- **输出与恢复行为**：root 输出 `gate_install=ok version=… daemon=… protocol=… install_mode=… resume_desired=0|1`。`resume_desired=1` → `install.sh` 写本地 `resumeKeepAliveOnLaunch=true`、`open`、轮询恢复 battery 终态（`protecting=yes`/`sleep_guard=on`/`gate_lease=held`/`gate_desired=yes`）；`resume_desired=0` → **删除本地 `resumeKeepAliveOnLaunch` 键**、不自动拉起保活，只 `open` + 等控制端口并打印 status，由用户手动开启（菜单点击或 CLI 两拍+确认窗）。
- 安装器写 state 是安装路径上 desired 的唯一来源（属于那次管理员授权）；装完后 App 的 resume/adopt hold 会再次把它置 true（幂等）。安装取消 → root 未运行 → 旧 state 原样；安装失败发生在替换 daemon/写 state 之后 → desired 为传入值，闸 0 + App 回退/重试逻辑兜底。
- **安装/卸载加固（评审 I-3）**：root 事务先把 App/staged App 整包复制到 `mktemp -d` 的 root 属主暂存区（生产 `/private/var/tmp`，700）并对副本验签（签名/runtime/identifier/版本/CDHash）；`replace` 的备份/换位只在该暂存目录内完成（不再用 `/Applications` 下可预测的 `.new.$$`/`.old.$$`），daemon 载荷从 root 属主副本安装并在落盘前复验；`install.sh --uninstall` 用固定内联 root 命令并核对删除/`SleepDisabled=0`/无残留（不执行 App 内脚本）；App 停止由 root 按可执行路径锚定（不按进程名 `pgrep`）。残余风险见 [SECURITY.md](../SECURITY.md) §2。

## 9. 控制通道、状态读数与日志

- 本机同用户 `CFMessagePort`（默认 `com.clamawake.app.control`；测试实例可用 `CLAMAWAKE_TEST_PORT` 覆盖，**经四条件测试门禁**——见 §12 与 [SECURITY.md](../SECURITY.md) §7），回调主线程，命令分派进 `StatusBarController.handle(controlCommand:)` 与菜单共用同一组方法；CLI 未连上端口时 `open -b com.clamawake.app` 拉起（`quit`/`readme` 除外）。
- 命令：`status`、`start [--wait]`、`stop`、`toggle`、`login on|off`、`mode plugged|battery`（兼容旧值 `normal/power`）、`battery-stop on|off|<5-95>`、`thermal-stop on|off`、`countdown off|0|<1-1440>`、`quit`、`readme`。`readme` 纯本地输出；`start --wait` 最多轮询 10s 直到不在 `starting`；保活已运行/启动中时 `start` 为幂等空操作。
- **CLI 退出码**：0 成功/读到状态/受理（含第二拍立即返回快照）；1 `phase=failed`；2 用法/参数越界；3 控制端口不可达；5 授权预告（需转达后重跑）。不新增退出码。
- **`status` 输出**（`key=value`）：`phase`、`display_id`、失败时 `error`、`protecting`、`login`、`sleep_guard`、`mode`、`power`、`battery_stop`、`thermal_stop`、`countdown`、`countdown_remaining`、`last_auto_stop`，0.4.0 在 `last_auto_stop` 之后**追加 5 行只读字段**：

| 字段 | 值 | 语义 |
|---|---|---|
| `gate_service` | `ready` / `not_installed` / `unavailable` / `mismatch` | 掌闸服务探测结果（`status` 时现探测一次；操作入口也会刷新） |
| `gate_lease` | `held` / `none` | 本 App 当前是否持有服务租约 |
| `gate_pending` | `confirm` / `apply` / 空（空闲） | `confirm`=确认窗等待点击；`apply`=密码窗/RPC/落闸/租约重连在途 |
| `gate_last_result` | `applied` / `cancelled` / `timeout` / `failed` / 空 | 最近一次闸操作结果（空=本次启动后无闸操作或新操作已开始） |
| `gate_desired` | `yes` / `no` / `unknown` | daemon `state.desired` 读数（`status` 时现读）：服务 ready 时取 state 值；未安装/不可达/读取失败=unknown；回退模式恒 unknown。只读，用于判读自动恢复资格 |

- `sleep_guard` 继续如实读实际 `pmset`（测试为假闸/假文件）；不用 `gate_lease` 冒充 `sleep_guard`。`gate_pending` 非空时 `status` 是快照（沿用「授权飞行中 status 是快照」的判读，更新为以 `gate_pending` 为空 + 终态字段为准）。
- **事件日志**：`~/Library/Logs/ClamAwake/shell.log`（ISO8601 + 单行 key=value，只追加不轮转）——原有 `auto-stop reason=<reason> <读数>` / `start-blocked reason=<reason> <读数>`；新增 `gate-confirm action=hold|release source=<cmd> result=allowed|cancelled|timeout|replaced`、`gate-write path=service|osascript action=hold|release source=<来源> result=applied|cancelled|timeout|failed`、`gate-service state=ready|unavailable|mismatch|not_installed`、`gate-lease-restored`、`gate-lease-lost action=rollback`、`gate-adopt result=…`、`gate-install result=ok|cancelled|failed`、`resume-denied reason=desired-false`、`resume-deferred reason=desired-unknown`、`resume-allowed`、`gate-desired value=true|false`、`auto-release-failed`。
- **守护进程日志** `/Library/Logs/ClamAwakeGate/gate.log`：ISO8601 前缀 + 单行 `key=value`，追加，root:wheel 644。事件：`start version=0.4.0 protocol=1`、`reconcile state=owned|clean|corrupt action=off result=ok|failed`、`pin-invalid` / `self-check-failed` / `self-check ok`、`client-accepted pid=…` / `client-rejected reason=requirement|uid|limit`、`hold pid=… count=… gate=… desired=… result=ok|failed`、`release pid=… count=0 gate=0 desired=false result=ok|failed`、`release-sweep count=0 gate=0 desired=false`、`disconnect-release pid=… count=0 gate=0 desired=kept`、`idle-exit`、`sigterm count=… owned=… gate=0 desired=kept`、`pmset-write target=1 ok=true` / `pmset-write target=0 ok=false error=…`。`stdio.log` 捕获 launchd 的 stdout/stderr（崩溃输出）。
- 排障读数：`launchctl print system/com.clamawake.gate`、`gate.log`、`/Library/Application Support/ClamAwakeGate/state.plist`（`desired`/`gate_owned`）、`pmset -g | grep -i SleepDisabled`、`status` 的 gate 五行。完整维护配方见 [MAINTENANCE.md](MAINTENANCE.md)。

## 10. 自动停止策略（`StopRules.swift`）

- **纯策略/副作用分离**：`StopPolicy.evaluate(rules:sample:)` 无 I/O 可单测；采样（IOPS 电量、`ProcessInfo.thermalState`、`systemUptime`）、定时器与停止动作在 `StatusBarController`。
- **判定顺序（先命中先返回）**：热压力 → 倒计时 → 电量。

| 规则 | 默认 | 范围/语义 |
|---|---|---|
| 电量阈值 | 开，20% | 仅用电池时且读到电量：`percent <= 阈值` 触发；阈值 5–95（CLI 校验；菜单预设 10/15/20/25/30/40/50% 加当前自定义值）；百分比向下取整（20.6%→20%）；只认内置电池；读不到电量不触发（此时阈值保护失效，`power` 也可能显示 `ac`）。`battery-stop <n>` 会同时把开关打开。 |
| 热压力 | 开 | `ProcessInfo.thermalState` 映射 nominal/fair/serious/critical；**serious 或 critical** 触发；未知枚举值按 serious（fail-safe）；不可配阈值。 |
| 倒计时 | 关（0） | 1–1440 分钟；保活进入 `running` 时起算；用单调时钟 `ProcessInfo.systemUptime` 秒；运行中改时长→按新时长从头计时；运行中改 0→取消；改电量/热规则不重置倒计时；停止/失败清截止时间。`countdown 0` 等价 `off`。 |

- **评估时机**：只在 `protecting=yes`（`running`）时评估；进入 running 立即一次 + 5s 轮询 + 电源变化回调 + 热状态变化通知 + 运行中改规则立即评估（`applyStopRules`）。`starting` 不触发。
- **开启前预检**：复用同一策略但 `deadline=nil`（只看热与电量）；电池档、用电池且 `percent <= 阈值`，或热压力 ≥ serious 时拒开（`phase=stopped`、`last_auto_stop=battery|thermal`、`start-blocked` 日志、`ControlAuth.consume()` 清两拍标记；不写也不清 `resumeKeepAliveOnLaunch`）。规则关闭时不拦；降回阈值以下/降温/接电后可再开（电池档两拍须重新预告）。已运行/启动中 `start` 不进入预检。
- **触发路径**：`performAutoStop` → 写 `last_auto_stop`、`lastStopWasPreflight=false`、日志 `auto-stop reason=… <读数>`、停监控、取消待确认/重连、置 `skipNextReleaseOnInactive`、`finishStop`、`gate.performAutoStopRelease`、best-effort 通知（`osascript display notification`，锁屏/勿扰/权限下可能不显示，不作唯一告知）。菜单顶部真自动停止显示「上次自动停止：…」，预检拒开显示「上次未开启：…」。
- **时钟与重启语义**：倒计时截止只存内存，基于 `systemUptime`（不受系统时间/NTP 跳变影响）；app 重启或 `resumeKeepAliveOnLaunch` 恢复时从进入 running 重新起算；规则持久化在 `UserDefaults`；`last_auto_stop` 仅进程内有效。跨系统睡眠的计时语义未实机验证。
- **自动停止收尾边界（双态，关键）**：
  - **服务模式（`gate_service=ready`）**：自动停止会经服务 release（即使未持租约也 release-sweep）→ 闸 off、`desired=false`、`gate_lease=none`、无残留、下次启动不自动恢复；不弹确认窗。release 失败重试 1 次，仍失败记 `auto-release-failed` 并显示残留警告，待对账/下次 stop 收。
  - **回退模式（`not_installed`/`unavailable`/`mismatch`）**：保留 0.3.11 边界——只停引擎/虚拟屏/断言（`protecting=no`），`sleep_guard` 可能仍为 `on`；不自动弹撤闸授权窗；由菜单出口/下次手动 stop/quit 收。插电档无闸，自动停止即完整停止、零授权。
- **不能声称**：低电量阈值在电池档**不构成防过放保护**；热压力停止只卸载虚拟屏负载、不保证散热；回退模式的自动停止不撤闸、无崩溃自愈。

## 11. 与 LidKeep 的差异

| LidKeep 机制 | ClamAwake 0.4.0 |
|---|---|
| 两个 root daemon（engine 写闸 + recovery 恢复）通过双向健康脉冲交棒 | 不照搬：闸不需要跨重启保持，单 daemon + 启动对账 + 空闲退出足够；崩溃由 launchd 重启 + `RunAtLoad` 对账覆盖 |
| Developer ID + team 的 `VerifiedListener` | 学骨架：同样的 listener 级验签；ad-hoc 下 requirement 换成 `identifier + cdhash`（+ Hardened Runtime） |
| 连接断开 → 释放租约；健康心跳/看门狗 | 学骨架并简化：连接=租约、多连接引用计数、无应用层心跳；断连即释放是崩溃自愈的唯一机制 |
| pkg + preinstall/postinstall 事务、pin App 的 cdhash | 学骨架：安装时计算并钉 CDHash；用 osascript 管理员授权跑 shell 事务（`gate-service.sh`），不引入 pkgbuild/公证 |
| 安装期在 App 内做 once 授权 | 学：`install.sh` 与 App 菜单入口都走同一次管理员授权；手工 DMG 用菜单安装 |
| 自动停止=自动恢复系统睡眠 | 服务模式下同样做到（release 自动撤闸）；回退模式保留 0.3.11 边界（不自动撤闸、无自愈） |

- ClamAwake 不引入第三方依赖（无 Sparkle、无公证链、无自动更新）；自动更新属候选⑤（本期不吸收，理由见 [DISTRIBUTION.md](DISTRIBUTION.md)）。崩溃/断电残留自愈（goal-18b9e3）在**服务模式**由 0.4.0 掌闸服务承担；回退模式仍未覆盖。
- 与其它睡眠工具的边界：`pmset -a disablesleep` 被本服务当作独占资源，不要同时用 LidKeep 或手工 pmset（见 §4、[SECURITY.md](../SECURITY.md) §6）。

## 12. 智能体三面

`skills/clamawake/SKILL.md`（技能装载面）、README/README.en 的「For AI agents」节（自取面）、`ClamAwake readme` 输出的 `AgentReadme.swift`（运行时面）三面同向：安装一次授权/菜单安装、两拍 + 确认窗（含 mode/quit）、退出码与轮询判读、新 status 字段（含 `gate_desired`）、自动停止/崩溃双态、自动恢复以 root desired 为准（伪造 resume 无效、quit 后不自动恢复）、卸载/回退、测试钩子门禁。当前靠人工同步 + grep 一致性核对（见 [ACCEPTANCE.md](ACCEPTANCE.md) §10），改动任一面须核对另两面。

**测试门禁与口径**：全部 `CLAMAWAKE_TEST_*` 仅在**测试签名副本**生效（`CLAMAWAKE_TEST_PORT` 已设 + `Bundle.main.bundleIdentifier` 非 nil 且 ≠ 生产 id + 本进程代码签名 identifier == bundle id 且 ≠ 生产 id；四条件，评审 C-1 修复后 symlink/裸路径/改 Info.plist 不重签均不生效）。全部自动化集成（`gate-service-e2e.sh`/`auto-stop-e2e.sh`）使用 `GateTestSupport/fake-engine.sh` 假引擎 stub（`CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING` + `CLAMAWAKE_TEST_ENGINE_PATH`），**不启动真实 `vd-engine`、不建虚拟屏**；真实 vd-engine 建屏/`--mirror-main` 归实机验收。测试 App 若起真实 `vd-engine` 与生产虚拟屏并存，可能触发 macOS ColorSync/WindowServer 泄漏卡死——自动化禁止创建真实虚拟屏（详见 [MAINTENANCE.md](MAINTENANCE.md) §3、[ACCEPTANCE.md](ACCEPTANCE.md) §2.1）。
