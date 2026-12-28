# 开发与维护

> 面向维护者。用户安装见 [README](../README.md)，机制见 [ARCHITECTURE.md](ARCHITECTURE.md)，验收见 [ACCEPTANCE.md](ACCEPTANCE.md)，发版见 [DISTRIBUTION.md](DISTRIBUTION.md)。

## 1. 环境

- macOS 14+（`LSMinimumSystemVersion=14.0`；本机验证机为 Apple Silicon 16 寸 MacBook Pro）；
- Xcode Command Line Tools（`swiftc`、`swift build/test`、`codesign`、`hdiutil`）；无第三方依赖，不需要 Xcode 工程或网络（`install.sh` 下载除外）；
- 仓库结构：`src/`（引擎/镜像工具）、`shell/`（SwiftPM 菜单栏壳 + 测试）、`scripts/`（构建/打包/安装）、`docs/`（本组文档）、`skills/clamawake/SKILL.md`（智能体技能形态）、`设计/`（历史实施单与设计单）、`调查/`（调研）、`评审记录/`（独立评审记录）、`deploy/`（已退役的 launchd plist）。

## 2. 构建与测试命令

```sh
swift build --package-path shell                  # 快速编译壳（debug）
scripts/build-app.sh                              # 完整构建 dist/ClamAwake.app（release + 引擎 + ad-hoc 签名）
swift test --package-path shell                   # 单测（StopRulesTests 12 + AutoStopMenuTests 3 = 15 例）
bash shell/Tests/Integration/auto-stop-e2e.sh     # 自动停止集成测试（先 build-app；约 2 分钟，98 项）
dist/ClamAwake.app/Contents/MacOS/ClamAwake --selftest   # 引擎宿主回归：建屏→停屏（生产空闲时跑）
```

集成测试前置与隔离：**只需系统 `SleepDisabled=0`**（否则脚本以退出码 9 中止）。测试使用 `dist/ClamAwake.app` 的临时副本（bundle id `com.clamawake.app.e2e`）、独立控制端口（`CLAMAWAKE_TEST_PORT=com.clamawake.app.e2e.control`）、假闸（`CLAMAWAKE_TEST_SLEEP_GUARD`）与临时日志目录，**可与正在运行的生产 app 并存**，不会给生产端口发命令（测试前后核对生产 pid 不变或未被拉起）。结束清理临时目录与测试 defaults 域。测试不触发真实 pmset 授权窗；不要在用户正在依赖真实闸的场景里把假闸变量带进生产进程。

## 3. 测试钩子：`CLAMAWAKE_TEST_*` 仅测试约定

以下环境变量**只在值有效时覆盖真实读数/状态**；正式运行不设置即走 IOPS / `ProcessInfo` / 真实 `pmset`。不要写进 LaunchAgent、wrapper 或用户环境。

| 变量 | 作用 |
|---|---|
| `CLAMAWAKE_TEST_BATTERY_PERCENT=<0-100>` | 覆盖电量百分比读数（越界夹到 0–100；非整数忽略） |
| `CLAMAWAKE_TEST_ON_BATTERY=1` 或 `0`（也接受 `true`/`false`） | 覆盖是否用电池；**空串/非法值按未设**（走真实读数） |
| `CLAMAWAKE_TEST_THERMAL=nominal/fair/serious/critical` | 覆盖热压力等级；非法值忽略走真实读数 |
| `CLAMAWAKE_TEST_SLEEP_GUARD=on` 或 `off` | **假闸**：只改内存态并同步回调，不读写真实 `pmset`、不弹 `osascript`；用于电池档自动停止不自动撤闸/手动 stop 撤闸的测试。未设/非法值走真实 `pmset` |
| `CLAMAWAKE_TEST_PORT=<端口名>` | 覆盖控制通道 `CFMessagePort` 端口（默认生产 `com.clamawake.app.control`）；测试实例用它隔离，不污染/不指挥生产 app |
| `CLAMAWAKE_TEST_LOG_DIR=<目录>` | 把 `shell.log` 改写到该目录（集成测试用临时目录，不污染 `~/Library/Logs/ClamAwake/shell.log`） |
| `CLAMAWAKE_ENGINE_PATH=<路径>` | 裸二进制跑 `--selftest` 时指到引擎（.app 形态优先用包内引擎） |

约定：这些变量是测试接缝，不是用户配置；文档与报错不要引导用户设置。新增注入点须保持「仅 env 有效值生效」并补单测。假闸只用于机制测试，不能替代真机 pmset 授权窗/残留闸验收。

## 4. 版本 bump 规则

- 发版或构建新产品版本前同步三处：`src/vd-engine.swift` 的 `engineVersion`、`scripts/build-app.sh` 的 `APP_VERSION` 与 `CFBundleVersion`（自增整数）、`shell/Sources/ClamAwake/ClamAwakeApp.swift` 菜单版本文字。
- `build-app.sh` 版本闸强制 `APP_VERSION == engineVersion`，不一致即中止；`CFBundleVersion` 与菜单文字不在闸内，人工核对（`docs/ACCEPTANCE.md` §1 有读数命令）。
- 引擎版本是应用与 `dsh-clamawake` 插件跨通道对账的机器读数（`vd-engine version`）；插件内引擎随插件发版同步，见 `dsh-clamawake/HANDOFF.md`。
- 当前工作树 0.3.11 已 bump 四值并本地提交 `4c09dfd`（代码/测试/设计单/调查/评审记录）；文档已随本地提交落地（未 push）。

## 5. 已退役：deploy plist

- `deploy/com.clamawake.vd-engine.plist` 是 2026-11-08 launchd 常驻方案的正本副本，**已退役**：产品最终形态为「app 自带登录项 `SMAppService.mainApp` + `resumeKeepAliveOnLaunch` + `CFMessagePort` 控制通道」。
- 不要把它安装到 `~/Library/LaunchAgents/` 或 `launchctl bootstrap`；那会拉起旧引擎并与 app 争同一虚拟屏。判读与回滚记录见 `HANDOFF.md`「2026-11-21 launchd 常驻方案判读」。
- 原文保留供历史查证；若将来回到 launchd 形态，先关 app 侧保活并更新 `ProgramArguments` 到当前引擎。

## 6. 历史坑索引（详见 HANDOFF.md）

- 显示/引擎：建屏前模式读数污染进程缓存（v0.3.1→v0.3.3 修）；镜像 slave 档位不能直接设；两块虚拟屏并存时档位被重排改写；`--hidpi` 使合盖态 WindowServer 满核，0.3.9 起固定非 HiDPI 1800×1169（`HANDOFF.md` 画布降档段）。
- 授权/退出：闸随保活生灭（0.3.8 语义回退）；两拍标记必须写 int（float 被 `defaults read` 成科学计数法）；授权飞行中 `status` 是快照；CLI `quit` 排主队列会自死锁、SIGTERM 被饿死（0.3.10 修，terminate 排 `RunLoop.main.perform` + 10s 兜底）；退出收尾期间 phase 沿不再撤闸；退出收尾不清 `resumeKeepAliveOnLaunch`（只有 `finishStop()` 清 false）；预检拒开清两拍标记、不写也不清 resume 键；运行中/启动中 `start` 幂等空操作。
- 构建/分发：`install.sh` 无参数在未发新版时会装回 latest 旧版（测试传本地 DMG）；`build-app.sh` 版本闸；无参数启动构建产物会起第二实例挂住冒烟（用假命令）；ad-hoc 首次需右键，不要 `xattr -d`。
- 测试：集成测试用独立 bundle id/端口/假闸后可与生产 app 并存；运行前只要确认 `SleepDisabled=0`。测试用 `dist/ClamAwake.app` 的副本，不覆盖 `/Applications`；测试产物与生产 app 不同 bundle id。

## 7. 日志与临时文件

- `~/Library/Logs/ClamAwake/shell.log`：只追加、当前不轮转；仅写自动停止与预检拒开事件，格式 `auto-stop reason=<reason> <key=value 读数>` / `start-blocked reason=<reason> <读数>`（无 `detail` 字段）；每次预检拒开写一行。
- `~/Library/Logs/ClamAwake/vd-engine.log`：引擎分辨率守护日志，超过 2MB 轮转为 `.1`。
- 测试临时目录在 `/tmp/clamawake-e2e.*`，脚本退出时清理；若中断可手动删除并 `defaults delete com.clamawake.app.e2e`。

## 8. 文档索引

| 文档 | 内容 |
|---|---|
| [README.md](../README.md) / [README.en.md](../README.en.md) | 用户门面、CLI、自动停止、For AI agents、排障 |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 分工、两档与授权、原子序与残留、自动停止策略、与 LidKeep 差异 |
| [ACCEPTANCE.md](ACCEPTANCE.md) | 静态/构建/单测/集成、CLI 契约、自动停止四格、读数位、不能声称项 |
| [DISTRIBUTION.md](DISTRIBUTION.md) | 构建链、版本闸、ad-hoc、install.sh、发版步骤、发布状态、候选⑤ |
| [SECURITY.md](../SECURITY.md) | 权限模型、电池档残留风险、漏洞报告 |
| [HANDOFF.md](../HANDOFF.md) | 项目长期上下文与逐版历史、机制认知底座 |
| [skills/clamawake/SKILL.md](../skills/clamawake/SKILL.md) | 智能体技能形态（与 README agent 节、`readme` 同向） |
| `设计/`、`调查/`、`评审记录/` | 实施单/设计单、调研、独立评审（历史过程材料；日期前缀命名） |
