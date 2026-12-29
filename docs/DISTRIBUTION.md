# 构建、分发与发版

> 适用版本：0.4.0（2026-12-29，开关免密 B：root 掌闸服务 + 自动恢复授权收归 root state；评审 C-1/C-2/I-1..I-5 修复**已复评通过**：spec ✅ 通过（附发布前条件）/ 质量 approved；新增 Critical 0 / Important 0；复评记录见 `评审记录/2026-12-29-开关免密-B-root掌闸服务评审.md`「复评（修复后）」14:48–15:12）。**发布状态（2026-12-30）：v0.4.1 已发版**——push + tag `v0.4.1` + GitHub Release（资产：`ClamAwake-0.4.1.pkg`，pkg 单通道；`install.sh`/DMG 自此退役出 Release，仓库保留仅供本地）。0.4.0 的内容全部随 0.4.1 发布，其历史发布准备记录如下；**已本地换装 0.4.0（15:21，`install.sh dist/ClamAwake.dmg` 两拍 + 一次管理员授权）**、掌闸服务已安装并运行（`/Applications` 0.4.0(12) CDHash `365d0487…`、`/Library` 服务文件与 pin/state 落盘 root:wheel）；实机 B/D/G 已实测、C/E/F/H/I/J/K/L/M/N 与真窗取消/超时待点验；`dist/ClamAwake.app` 已用最终代码（含 AgentReadme/install.sh 文字收尾）构建为 0.4.0（`CFBundleVersion 12`、协议 1、App/daemon/vd-engine 均 ad-hoc + Hardened Runtime）；**最终构建（15:00 重建）CDHash：App `365d0487d913bb85f3ce416a579274e212d43817`、daemon `1edf5651ff46899ac8f1c9038dd4397a61375073`**（14:44 构建 `476303c4…`、更早 `f5c121b9…` 等仅历史注记）；**`dist/ClamAwake.dmg` 于 15:00 用最终代码重建**，`hdiutil verify` VALID，挂载核对 DMG 内 App/daemon CDHash == dist（复评独立核对）；读数见 [ACCEPTANCE.md](ACCEPTANCE.md) §1。实机验收（2026-12-29 15:21–15:26）：B 升级安装、D AI 两拍 + 确认窗允许路径、G App 被杀自动撤闸 + desired 自动恢复已过；C/E/F/H/I/J/K/L/M/N 与真窗取消/超时待点验（自动化/复评/15:00 最终构建单实例 e2e 已收口：1016/0、auto-stop 98/0、swift test 202/202、gate-install-test 572/572；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已生效）。发版（push/tag/Release）待用户决定。

## 1. 构建链

```sh
scripts/build-app.sh    # 版本/协议闸 → SwiftPM release（壳 + daemon）→ 编译引擎 → 组装 .app（含 Gate payload）→ ad-hoc + Hardened Runtime 签名 → 自检并打印 CDHash
scripts/make-dmg.sh     # 先跑 build-app.sh → 组装 App + /Applications 符号链接 → UDZO DMG → 挂载核对 Gate payload/签名 → hdiutil verify
scripts/make-pkg.sh     # 先备好 dist/ClamAwake.app（跑过 build-app.sh）→ staging 组装 → pkgbuild + productbuild → dist/ClamAwake-<ver>.pkg（双击安装，见 §10）
```

- `build-app.sh` 六步：① 版本/协议闸（见 §2）；② `swift build --package-path shell -c release` 产出 `ClamAwake` 壳与 `ClamAwakeGate` 守护进程（`ClamAwakeGateTestHost` 不拷入 App）；③ `swiftc -O src/vd-engine.swift` 编引擎入 `Contents/Resources/vd-engine`；④ 组装 `Contents/MacOS/ClamAwake`、`Contents/Resources/Gate/com.clamawake.gate`、`Contents/Resources/Gate/gate-service.sh`（755）、图标、`Info.plist`；⑤ 签内层先、外层后（全部 `--options runtime`）：`vd-engine` → daemon（`--identifier com.clamawake.gate`）→ App（identifier 由 Info.plist 的 `com.clamawake.app` 决定）；⑥ 自检 `codesign --verify --deep --strict --all-architectures`、runtime 标志、Identifier、版本、payload 可执行、`vd-engine version`；打印 `APP_CDHASH` / `DAEMON_CDHASH`（**不在构建期钉 pin**——pin 由安装时按磁盘实际装好的 App/daemon 计算写入）。
- `make-dmg.sh` 先重跑 `build-app.sh`（保证打包的是当前源码的同一构建），再产出 `dist/ClamAwake.dmg`（卷名 ClamAwake，内含 app 与 Applications 快捷方式）；打包前与挂载后各校验一次 App 内 `Contents/Resources/Gate/com.clamawake.gate` 存在且可执行、`gate-service.sh` 可执行、`vd-engine` 可执行、签名可验（deep + runtime + identifier），`hdiutil verify`。**脚本不显式比对 CDHash**——发版/验收时须挂载 DMG 核对内部 App CDHash 与 `dist/ClamAwake.app` 一致（命令见 [ACCEPTANCE.md](ACCEPTANCE.md) §1），避免残留旧构建产物。
- 不引入任何第三方依赖（无 SwiftPM 外部包、无 Sparkle）；`dist/`、`构建/` 不入库；构建不改 `/Applications`、`/Library`。
- **产物一致性教训**：代码/脚本改动后必须重跑 `build-app.sh`（CDHash 随内容变化）；再重跑 `make-dmg.sh`。12-29 曾多次出现 `dist/ClamAwake.app` 已重建而 DMG 仍是旧 App 的情况（旧构建/旧 DMG 均作废）；复评后最终 **15:00** 重建的 DMG 内 App/daemon == dist；发版前用 §8 的挂载核对读数确认二者一致。

## 2. 版本同步与版本闸

**六处同步**（发版前必须一致）：

1. `src/vd-engine.swift` 的 `engineVersion`（当前 `0.4.0`）——`vd-engine version` 的机器读数；
2. `scripts/build-app.sh` 的 `APP_VERSION`（`0.4.0`）与 `BUNDLE_VERSION`/`CFBundleVersion`（`12`）；
3. `shell/Sources/ClamAwake/ClamAwakeApp.swift` 菜单版本文字（`ClamAwake v0.4.0`）；
4. `shell/Sources/ClamAwakeGateCore/GateProtocol.swift` 的 `serviceVersion`（`0.4.0`）与线协议版本 `version`（`1`）；
5. `shell/Resources/Gate/gate-service.sh` 的 `APP_VERSION="0.4.0"`、`BUNDLE_VERSION="12"`、`PROTOCOL_VERSION=1`；
6. `scripts/build-app.sh` 自检里的 `Info.plist` 版本（由 `APP_VERSION`/`BUNDLE_VERSION` 写入）。

**版本闸（`build-app.sh` 构建前硬校验，不一致直接中止）**：`APP_VERSION == engineVersion`；`GateProtocol.version == gate-service.sh PROTOCOL_VERSION`；`GateProtocol.serviceVersion == APP_VERSION`；菜单版本文字 == `APP_VERSION`；`gate-service.sh` 含 `PROTOCOL_VERSION=<同值>` 与 `APP_VERSION="<同值>"`。`CFBundleVersion` 与 `gate-service.sh` 的 `BUNDLE_VERSION` 由构建自检/安装校验覆盖（人工 bump 时一并改）。
**协议版本**：线协议 `GateProtocol.version = 1`；只有改了请求/回复字段语义时才升，并在 `gate-service.sh`/App/daemon 同步；App 探测时 pin/回复协议不等 → `gate_service=mismatch` → 回退管理员密码路径，提示修复/重装。
**当前状态（2026-12-29）**：0.4.0 六处已 bump；`build-app.sh` 版本闸通过（App/引擎/菜单=0.4.0、协议=1、BundleVersion=12）；`vd-engine version`=0.4.0、Info.plist=0.4.0/12。

## 3. 签名与首次打开

- 当前为 **ad-hoc 签名 + Hardened Runtime**（`codesign --force --sign - --options runtime`，无 Developer ID、无 Team、未公证）。App 主可执行体、内嵌 daemon（identifier `com.clamawake.gate`）、`vd-engine` 三处均带 `flags=0x…(adhoc,runtime)`。
- 用户分发路径：下载 DMG → 拖入 `/Applications` → **右键 ClamAwake → 打开**（首次绕过 Gatekeeper 对未签名应用的拦截）；macOS 15+ 也可能需要在「系统设置 → 隐私与安全性」里允许。安装服务还需要用户输入一次管理员密码（见 §4/§5）。
- **不要**指导用户用 `xattr -d com.apple.quarantine` 清隔离标记；**不要**宣称「已公证 / 无拦截」。正式签名公证属候选⑤（见 §9）。
- **身份锁定（机制更正，评审 I-5）**：安装时 pin 记录 App 与 daemon 的 CDHash（40 位小写 hex）；daemon 准入 = SecCode 进程有效性 + pin 的 identifier + CDHash（只接受 `identifier "com.clamawake.app" and cdhash H"<pin>"` 的客户端），App 同样按 pin 锁定 daemon。**改内容/Info.plist 不重签不会改变 CDHash，被拒来自 SecCode 有效性/资源封条校验失败（`codesign --verify` 失败）；重签或换构建才会改变 CDHash/签名 → 旧 pin 不匹配** → `gate_service=unavailable`（回退密码）→ 菜单「修复掌闸服务（重新授权）…」重钉。同一构建复制/移动到别处（含 symlink）不失效（不钉路径），但测试钩子门禁在 symlink/裸路径下不生效（评审 C-1）。
- **ad-hoc 的安装信任残余风险**：管理员授权窗无法密码学绑定到 App 载荷；**in-app 安装/修复/卸载仍会经管理员授权由 root 执行用户可写 App 内的 `gate-service.sh`**（`install.sh` 同理）——已做 root 属主暂存区复制、对 root 副本验签、实际落盘副本复验、`replace` 暂存区内换位、`install.sh --uninstall` 固定内联命令与删除核对等纵深防御，但无 Developer ID 下未密码学解决——详见 [SECURITY.md](../SECURITY.md) §2；将来 Developer ID + 公证路线另立卡。

## 4. `install.sh` 行为（单命令安装/换装，0.4.0）

用法：`curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh`（从最新 Release 取 DMG）；测试/离线用 `sh scripts/install.sh <本地 DMG 路径>`；卸载用 `sh install.sh --uninstall`。

**安装/升级（一次管理员授权）**：
1. **取包**：无参数时下载 `releases/latest/download/ClamAwake.dmg`；带本地路径则校验文件存在。
2. **root 自读旧状态（评审 I-2；`install.sh` 不再读取 App 的 `status` 文本或按进程名 `pgrep`）**：`gate-service.sh` 的 `replace` 自行读取旧 root `state.plist` 与实际 `pmset`：**`resume_desired=1` 仅当旧 state 有效（`gate_owned`/`desired` 均可解析）且 `desired=true` 且 `gate_owned=true`**（存在经授权的活跃闸持有）；旧 0.3.11 首次升级（无 state）、残留闸、仅 plugged 保活、App 未运行、state 损坏 → `resume_desired=0`。`--was-gate-on`/`--desired`/`--resume-desired` 退役为兼容参数（校验取值后忽略）。
3. **两拍预告**：`auth_announced_recently install` 不成立 → 写标记（`authAnnouncedAt` int 秒 + `authAnnouncedAction=install`）→ 打印 `needs_user_auth=yes` 与 `prompt_text=即将弹出管理员授权窗：请先告知用户「输入管理员密码以完成安装（…）」，用户准备好后重新执行本命令` → **exit 5**（不挂载、不弹窗、不改动）。
4. **第二拍**：消费标记 → 挂载 DMG → `osascript … with administrator privileges` 调 DMG 内 App 的 `gate-service.sh replace --staged-app <staged> --target /Applications/ClamAwake.app`（一次授权覆盖整条事务；不再传旧状态派生参数）。**授权取消/失败** → 输出 `已取消：未安装掌闸服务，未改动现有安装`、**exit 4**（重试须重新两拍）；**root 事务失败** → stderr 诊断 + `安装未完成：系统睡眠已恢复默认；请重跑本脚本（幂等）`、**exit 1**。
   - root 事务（`replace`）顺序：**先在 root 属主暂存区（`mktemp -d`，生产 `/private/var/tmp`，700）复制 staged App 并对 root 副本验签（签名/runtime/identifier/版本/CDHash）**，单独留 daemon 载荷 root 副本 → 目标检查（拒绝 symlink/非 ClamAwake）→ **读旧 root state 与实际 `pmset`：`resume_desired` 按 I-2 规则计算；若实际 `SleepDisabled=1` 或旧 state owned（含损坏→owned）先 `pmset -a disablesleep 0` 并核对**（失败 exit 21，旧 App/旧服务不动）→ 优雅退出旧 App（`launchctl asuser <console_uid> osascript -e 'quit app "ClamAwake"'`，等 ≤10s → SIGTERM → SIGKILL；按可执行路径锚定，不按进程名）→ bootout 旧 daemon → 在暂存区内完成旧/新换位（不再用 `/Applications` 下 `.new.$$`/`.old.$$`）、核对 CDHash 与 staged 一致、`chown` console:admin → 从 root 副本装 daemon/plist/pin/state（state `{gate_owned=false, desired=resume_desired}`；pin 的 `client_cdhash` 用安装到 target 后的实际 hash；daemon 落盘前对 root 副本复验）→ bootstrap → 校验 `launchctl print`、pin 与磁盘 hash、`SleepDisabled=0`、plist lint → 成功输出 `gate_install=ok version=… resume_desired=0|1`。失败保持闸 0、旧 App 不再启动；重跑幂等。
5. **卸载 DMG、拉起并按 root 输出恢复**：`install.sh` 只采信 root 输出的 `resume_desired=0|1`（缺字段即失败 exit 1）。**`resume_desired=1`** → 写本地 `resumeKeepAliveOnLaunch=true` → `open -b com.clamawake.app` → 轮询 `status`（最多约 12s）直到：不在 `starting`、`gate_service=ready`、`gate_pending=` 空、`protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`gate_desired=yes`；超时 → 打印 status + stderr、**exit 1**。**`resume_desired=0`** → **删除本地 `resumeKeepAliveOnLaunch` 键**（不写 true；防残留）、`open`、等控制端口就绪并打印 status（不自动拉起保活；旧 0.3.11 首次升级、plugged、残留闸、App 未运行均走此路；由用户手动开启——菜单或 CLI 两拍+确认窗）。
6. 打印 `readme`；**exit 0**。

**退出码（install.sh）**：`0` 成功；`1` 一般失败/恢复超时；`2` 用法错误；`4` 管理员授权被取消/失败（未改动）；`5` 两拍预告。

**`--uninstall`（两拍 + 一次管理员授权）**：
1. 若 pin/plist/daemon/`ClamAwakeGate` 目录/日志目录都不存在 → 输出 `gate_service=not_installed` 说明，**exit 0**（不弹授权、不取包）；任一残留按已安装处理。
2. 读旧状态 → 两拍（`authAnnouncedAction=uninstall`；prompt_text「输入管理员密码以卸载掌闸服务并恢复系统默认睡眠（之后电池档开关需要管理员密码；当前保活会停止）」）→ 第二拍消费标记。
3. root 卸载：**固定内联 root 命令（不执行用户可写 App 内的 `gate-service.sh`，评审 I-3）**：实际 `SleepDisabled=1` 或旧 state owned → `pmset 0` 并核对 → 按可执行路径锚定停 App（等 ≤10s，SIGTERM/SIGKILL 兜底）→ bootout daemon 并等 `launchctl print` 消失 → 删 plist、daemon、`ClamAwakeGate` 目录（pin/state）、`ClamAwakeGate` 日志目录 → **root 侧与脚本两侧核对**关键路径已删、`SleepDisabled=0`、无残留 job/进程（失败返回非零）。授权取消 → **exit 4**；失败 → **exit 1**。
4. 打印 `gate_service=not_installed`、`已卸载：电池档开关将回退为管理员密码授权；ClamAwake 已停止`；**exit 0**。

**已知坑**：无参数运行 `install.sh` 会装 `releases/latest` 对应的版本；**当前 latest 是 v0.3.10，且该 Release 只有 `ClamAwake-0.3.10.zip` 资产（没有 `install.sh`、没有 `ClamAwake.dmg`）**——在 0.4.0 发版补齐资产前，`releases/latest/download/install.sh` 与 DMG 下载链路不可用；本地测试必须传本地 DMG 路径，避免降级/404。

## 5. 手工 DMG 安装 + 菜单安装掌闸服务（0.4.0）

- 把 DMG 里的 `ClamAwake.app` 拖进 `/Applications`（覆盖/全新）——不跑 `install.sh` 时**不会**安装掌闸服务。
- 未装服务（`gate_service=not_installed`）：电池档开关仍走 0.3.11 的管理员密码路径（两拍仍在；prompt 为密码措辞）；菜单「掌闸服务」显示「当前：管理员密码授权（未安装掌闸服务）」+「安装掌闸服务（一次授权，之后开关免密）…」。
- 点「安装掌闸服务（一次授权，之后开关免密）…」→ App 进入维护窗口（抑制租约失联回滚）→ 直接弹一次管理员授权，跑内置 `gate-service.sh install --in-app --app <Bundle.main.bundlePath>`（`--was-gate-on`/`--desired` 已退役为兼容参数，忽略）。
  - **root 自读旧 state 与实际 pmset（评审 I-2/I-4）**：`resume_desired=1` 仅当旧 state 有效且 `desired=true` 且 `gate_owned=true`；否则 0。若实际 `SleepDisabled=1` 或旧 state owned（含损坏）先 `pmset 0` 并核对；`install` 同样在 root 暂存区复制 App 并对 root 副本验签（I-3）。
  - **不停止当前保活**：若保护中且 battery 档，旧 daemon bootout 会让闸短暂 off，新 daemon 起来后 App 的 reconnect/adopt hold 恢复（通常 <2s）；若正在用 osascript 闸保护（首次装服务，旧 state 无/owned=false → 残留闸会被 root 先清 0），App 探测 ready 后 adopt lease（hold；pmset 1 幂等），闸不中断。装完 App 的 reconnect/adopt hold 把 desired 置 true（幂等）。
  - 授权取消 → 提示「已取消，未改动」（旧路径/现有保活不受影响）；安装失败 → 提示失败与日志路径，App 刷新探测（多数回退密码）；若旧 daemon 已被 bootout 且租约丢失 → 回滚保活（闸 0、保活停）。
  - 成功 → 刷新探测至 ready（≤3s）→ 若 `leaseWanted && !leaseHeld` → hold（`.maintenance`）→ 菜单显示「掌闸服务：就绪（开关免密）」。
- 卸载入口：菜单「掌闸服务」→「卸载掌闸服务（恢复密码授权）…」：若保护中且 battery 档 → 先提示「卸载将关闭当前保活并撤闸；之后电池档需管理员密码」，允许 → release + finishStop；然后管理员授权跑 `gate-service.sh uninstall`（无 `--stop-app`）；完成后回退 osascript 路径。plugged 保护中/未保护：不打断，直接卸载（残留闸按实际 `pmset`/旧 state owned 清并核对 0）。菜单路径仍经管理员授权执行 App 内 `gate-service.sh`（I-3 残余风险，见 SECURITY §2）。
- 服务 `ready` 时菜单还提供「修复掌闸服务（重新授权）…」；`unavailable` / `mismatch` 时菜单提示「掌闸服务异常（回退管理员密码）；建议重新安装/修复…」/「版本不匹配」并给修复/卸载项。
- **手工安装的授权只有这一次**；之后每次升级构建/改 CDHash 都要重钉（`install.sh` 换装会自动重钉并仍只弹这一次授权；手工只拷 App 不装服务会 CDHash 不匹配 → 回退密码 → 菜单修复重钉）。

## 6. 升级、重钉与回滚

- **升级/重钉**：每次 `install.sh` 安装/升级都重算 App 与 daemon 的 CDHash 并重写 pin（即使版本相同）；每次重钉都需要那次管理员授权（两拍预告）。构建产物 App 的 CDHash 随构建变化；不能用旧 pin。升级后旧 App 被停止并替换，旧 App 无法再连新 daemon；旧 daemon 被替换。
- **部分升级**（手工只拷 App 不装服务，或装服务后换了另一构建的 App）：CDHash 不匹配 → daemon 拒绝 → `gate_service=unavailable` → 改闸回退 osascript；菜单「修复掌闸服务（重新授权）…」重钉即可。仅把同一构建的 App 移到别处/复制：CDHash 不变 → 仍可用；确实换了构建则重装服务。
- **换装/重钉会重置 state.desired**：root 自读旧 root state 与实际 pmset 计算 `resume_desired`（仅旧 state 有效且 desired=true 且 gate_owned=true → 1；旧 0.3.11 首次升级、plugged、残留闸、App 未运行、state 损坏 → 0）。**升级后不再保证自动恢复保活**：`resume_desired=0` 时 `install.sh` 删除本地 resume 键、不自动拉起；用户手动开启（菜单或 CLI 两拍+确认窗）。这是评审 I-2 的安全优先偏离（原设计用 App 状态/参数接续 desired）。
- **安装失败/中断**：pin 在 daemon/plist 到位后、bootstrap 前写；中断在 pin 之前 → 旧 pin（或无 pin → `not_installed`/`unavailable`）→ 回退安全；中断在 pin 之后、bootstrap 前 → 下次 App 探测触发 launchd 按需启动（plist 已在）或重跑安装修复。
- **回滚到密码授权路径（不降级 App）**：菜单「卸载掌闸服务（恢复密码授权）…」或 `sh install.sh --uninstall` → 卸载服务后 0.4.0 App 自动 `gate_service=not_installed`，所有改闸走 osascript 密码窗（两拍、mode/quit 两拍、确认窗逻辑仍留在 App 内但不再触发）；卸载删除 state（desired 随之消失）；回退模式启动恢复沿用本地 resume 键 + osascript。
- **退回旧版 0.3.11**：先卸载掌闸服务（确认 `launchctl print system/com.clamawake.gate` 失败、系统 `SleepDisabled=0`）→ 退出 ClamAwake → 用旧 DMG/旧 install.sh 覆盖安装 0.3.11（或 `cp -R` 旧 App 到 /Applications）→ 验证 `vd-engine version`=0.3.11、plist 不存在、`pgrep -lf com.clamawake.gate` 无、`pmset -g` 为 0、电池档开关恢复密码窗。**漏卸服务直接装旧版**：旧 App 不会连 daemon（无租约、空闲退出、不持闸），不阻塞使用，但 `/Library` 残留文件与 pin 指向新 App CDHash——建议先清理。
- **不装服务也能用 0.4.0**：回退模式等价 0.3.11 行为（但 `mode`/`quit` 两拍是 0.4.0 新增的 CLI 行为变化）。
- **从 0.3.11 首次升级的预期行为（实机验收 B 用）**：无旧 root state → `resume_desired=0`；root 先清残留闸（实际 `SleepDisabled=1` → `pmset 0`）；`install.sh` 删除本地 resume 键、`open` App 但不自动拉起保活；升级后 `status` 应为 `gate_service=ready`、`protecting=no`、`sleep_guard=off`、`gate_lease=none`、`gate_desired=no`；用户手动 `start`（两拍 + 确认窗）或菜单开启后才恢复保活。**不要沿用旧验收预期的「升级后自动恢复 battery 保活」**。

## 7. 发版步骤（动作序，0.4.0）

1. **收口代码/脚本/测试**：确认独立评审与**复评已通过**（复评-5 发布前条件：自动化与 15:00 构建单实例 e2e 已收口；用户在场实机 A–N 待做）；bump 六处（§2）；commit（只提交本次相关路径）。**不要**提交 `dist/`、构建产物、测试临时文件。
2. **构建**：`scripts/make-dmg.sh`（bump 之后再构建，产物不早于源码；`build-app.sh` 版本闸须通过）。
3. **冒烟与静态核对**：`vd-engine version`=0.4.0；Info.plist 0.4.0/12；App/daemon `codesign -dv` 含 `runtime`、Identifier 分别为 `com.clamawake.app`/`com.clamawake.gate`；`codesign --verify --deep --strict --all-architectures` 通过；`gate-service.sh` 可执行；`ClamAwake readme` 纯本地输出（不要无参数启动构建产物，会起第二实例挂住）；`__usage_probe__` exit 2；**挂载 DMG 核对内部 App/daemon CDHash 与 `dist/ClamAwake.app` 一致**；按 [ACCEPTANCE.md](ACCEPTANCE.md) 跑单测/脚本测试/集成（含 `gate-service-e2e.sh`、`auto-stop-e2e.sh`）。
4. **推送与发布**：`git push` → `git tag -a v0.4.0` → push tag → `gh release create v0.4.0 dist/ClamAwake.dmg scripts/install.sh --title "v0.4.0" --notes-file <notes>`（稳定版不勾 pre-release；保证 `ClamAwake.dmg` 与 `install.sh` 两个附件都在，供 latest 下载链路使用）。
5. **换装（需用户在场，一次管理员授权）**：`sh scripts/install.sh dist/ClamAwake.dmg`（两拍：首跑 exit 5 → 转达 → 5 分钟内重跑弹一次管理员授权）→ 按 ACCEPTANCE §6 实机验收 A–N；核对 `/Applications` 版本、`status` 的 `gate_service=ready`、`gate_desired=yes`、`/Library` 文件属主/权限与 pin 字段。
6. **Known Issues**：按惯例在旧 Release 页补现象/影响面/缓解/修复版指向（若涉及旧版缺陷）。

发版说明写清真实状态（未做的实机验证不得写成已验证）；`git status` 确认没有把 `dist/`、构建产物、测试临时文件带进 commit。

## 8. 发版资产与当前发布状态

- **v0.4.0 目标资产**：`ClamAwake.dmg`（内含 0.4.0 App + Gate payload）+ `install.sh`（同批上传，不打包进 DMG；staged App 自带 `gate-service.sh`）。
- **当前状态（2026-12-29 15:26 收口时）**：0.4.0 **未发版、未 push、未 tag**；**已本地换装 0.4.0（15:21）**——`/Applications/ClamAwake.app` 0.4.0(12)、CDHash `365d0487…`、runtime；掌闸服务已安装并运行（`/Library/PrivilegedHelperTools/com.clamawake.gate` root:wheel 755、plist root:wheel 644 `RunAtLoad=true`、pin/state root:wheel 644；`launchctl print system/com.clamawake.gate` 可见）；实机 B/D/G 已过（见 [ACCEPTANCE.md](ACCEPTANCE.md) §6）；收口时系统状态为保护中（`phase=running`、`protecting=yes`、`sleep_guard=on`、`gate_lease=held`、`gate_desired=yes`、`SleepDisabled=1`，display 7）。
- 当前 latest Release 仍为 v0.3.10（资产只有 `ClamAwake-0.3.10.zip`，无 `install.sh`/`ClamAwake.dmg`）；v0.3.8 资产为 `ClamAwake.dmg` + `install.sh`。发 0.4.0 时须同时上传 `ClamAwake.dmg` 与 `install.sh`，修复 latest 资产清单一致性；在此之前不要用无参数 `install.sh` 安装（会 404 或装回旧版）。
- 构建/DMG 核对读数（2026-12-29 复评后最终，15:00 构建）：版本 0.4.0 / CFBundleVersion 12 / 协议 1；App/daemon/vd-engine 均 `adhoc,runtime`；Identifier 分别 `com.clamawake.app` / `com.clamawake.gate` / `vd-engine-…`；deep verify 通过；`gate-service.sh` 755；`vd-engine version`=0.4.0 arch=arm64；**App CDHash `365d0487d913bb85f3ce416a579274e212d43817`、daemon CDHash `1edf5651ff46899ac8f1c9038dd4397a61375073`**；**DMG 15:00 用最终代码重建，`hdiutil verify` VALID，挂载核对 DMG 内 App/daemon CDHash == dist**（复评独立核对；14:44 旧构建 `476303c4…` 与更早 `f5c121b9…` 仅历史注记）。计数：`swift test` 202/202（App 105 + Gate 97）、`gate-install-test.sh` 572/572、`gate-service-e2e.sh`（假引擎）PASS=1016 / FAIL=0（场景 1–21，单实例；新增 20 C-2 / 21 I-1；15:00 最终构建单实例全量复跑 1016/0，`/tmp/clamawake-e2e-final5.log` 15:17）、`auto-stop-e2e.sh` 98/0。**测试运行注意**：`gate-service-e2e.sh`/`auto-stop-e2e.sh` 不可并发（共享固定 defaults 域/全局 pkill 互踩），须单实例串行；单实例锁 `/tmp/clamawake-gate-e2e.lock` 已实现（`gate-service-e2e.sh`/`auto-stop-e2e.sh` 共用；mkdir 原子锁+pid、陈旧锁自动清、trap 释放；并发 ABORT）。自动化集成（假引擎）与实机验收状态见 [ACCEPTANCE.md](ACCEPTANCE.md)。

## 9. 已知边界与后续路线

- **未公证、无自动更新**：当前无 Apple Developer Program / Developer ID 证书 / 公证凭据；无 Sparkle 或更新 feed；用户需手动重新下载安装。
- **ad-hoc 安装信任残余风险**：管理员授权无法以密码学方式绑定到 App 载荷；in-app 安装/修复/卸载仍由 root 经管理员授权执行用户可写 App 内 `gate-service.sh`（已做 root 暂存/复验/内联卸载等纵深防御；详见 [SECURITY.md](../SECURITY.md) §2）；不声称「安装不可篡改」。
- **已知限制（实机 2026-12-29）**：`kill -9` ClamAwake 后 daemon 自动撤闸（≤0.25s）与 desired 自动恢复均按设计；但 App 子进程 `vd-engine`/`caffeinate` 仍为孤儿（与旧版同源，需手工清理；后续卡「崩溃后孤儿 vd-engine/caffeinate 清理」）；装机后首次 `status` 曾 `gate_service=unavailable`（冷启动竞态；空闲退出后冷启动 0.56s 正常）。
- **独占 pmset**：装服务后不要与 LidKeep/手工 `pmset -a disablesleep` 同时改写同一开关（hold/release 会接管所有权并互相覆盖）。
- **候选⑤「公证签名分发＋后台自动更新」本期不吸收**：依赖付费 Apple Developer 账号、Developer ID Application/Installer 证书、notarytool 凭据、Sparkle 依赖与签名更新 feed，属账号/身份与发布决策而非纯工程实现；且半成品更新器（无稳定签名身份）比没有更差。
- **后续路线**：待用户决定是否投入 Apple Developer Program 后另立卡——①签名与公证分发（Developer ID、Hardened Runtime、notarytool + stapler、签名 DMG/PKG、去掉首次右键、Gatekeeper 实测；可改 SMAppService 或签名 pkg）；②自动更新（锁定 Sparkle 版本/校验和、Ed25519 密钥、独立签名 feed、频道校验、退出安装与回退）。
- 回退模式（未装服务）保留 0.3.11 的边界：自动停止不自动撤闸、无崩溃自愈；服务模式才有自动撤闸与崩溃/被杀/断电对账（见 [ARCHITECTURE.md](ARCHITECTURE.md)）。

## 10. PKG 双击安装包（make-pkg.sh，0.4.1）

Lulu 式安装体验：双击 `dist/ClamAwake-<ver>.pkg` → Installer.app 走完安装，授权框出现在 Installer 流程内（**支持 Touch ID/Apple Watch，不再输管理员密码**）——区别于 install.sh 的 osascript 密码框。

- **构建**：先跑 `scripts/build-app.sh` 备好 `dist/ClamAwake.app`，再 `scripts/make-pkg.sh`：前置校验（codesign 验签 + 版本闸：Info.plist `CFBundleShortVersionString`/`CFBundleVersion` 与包内 `gate-service.sh` 的 `APP_VERSION`/`BUNDLE_VERSION` 一致）→ staging 组装 payload（Applications/ClamAwake.app）与脚本（scripts/pkg/{preinstall,postinstall}）→ `pkgbuild` 组件包 → `productbuild`（distribution 模式，customize=never）→ 自检（`pkgutil --expand/--expand-full` 核对 Distribution/PackageInfo/Scripts/payload）。版本号从 dist App 读取，不在脚本硬编码。
- **preinstall（root）**：铺装 payload 前按可执行路径锚定（`^/Applications/ClamAwake[.]app/...`）优雅停旧 App（quit → TERM → KILL 兜底），停不掉即中止（此时系统未改动）。不动 /Library、不改 pmset。
- **postinstall（root）**：① 版本闸（同 build/install 口径，不等即失败）；② 直接以 root 执行 `gate-service.sh replace --staged-app /Applications/ClamAwake.app --target /Applications/ClamAwake.app`——与 install.sh osascript 里跑的是**同一条 root 事务**（root 暂存区验签/换位、撤闸、重装掌闸服务、重钉 pin、自读旧 state 算 `resume_desired`），pkg 脚本已是 root，**不再走 osascript 弹框**；③ 只采信 root 输出 `resume_desired` 写/删用户域 `resumeKeepAliveOnLaunch`（以 console 用户身份 `sudo -u + launchctl asuser` 执行 defaults/open/status，不写进 root 偏好域）；④ `open -b com.clamawake.app` 拉起 + ≤12s 落定轮询（resume_desired=1 要求 protecting/sleep_guard/gate_lease/gate_desired 终态）。
- **安全保护点**：版本闸不过 → pkg 中止（App 已铺装但服务未重装，App 探测 `gate_service=unavailable` 自动回退管理员密码路径，无半坏特权状态）；replace 失败 → pkg 中止，replace 内部保证撤闸/服务安全回退；轮询超时**不让安装失败**（resume 键已落盘，下次打开 App 自动恢复，警告写进安装器日志）；pkg 铺装 App 由 Installer 原子处理，postinstall 只在其后接力。
- **本地验证边界**：已验——结构（expand/PackageInfo/Scripts/payload）、脚本语法（bash -n）、版本闸正反两路 dry-run（篡改 BUNDLE_VERSION 即拦）、pkgbuild/productbuild 退出码 0；**只有真实双击安装才能验**——Installer.app 授权框形态（Touch ID）、preinstall 停旧 App 真实行为、replace 在 root 安装环境下的完整事务、resume 自动恢复落定。
