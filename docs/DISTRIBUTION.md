# 构建、分发与发版

> 适用版本：0.3.11 工作树（2026-12-28）。**发布状态（截至 2026-12-28 文档终稿时）：0.3.11 尚未发版**——代码/测试/设计单/调查/评审记录已本地提交 `4c09dfd`，文档已随本地提交落地（未 push）；未 push、未 tag、未建 Release、未换装 `/Applications`（仍为 0.3.10）；`dist/ClamAwake.app` 已用最终 `AgentReadme` 重建为 0.3.11（20:57），`dist/ClamAwake.dmg` 仍是 11-23 旧产物（未重建）。

## 1. 构建链

```sh
scripts/build-app.sh    # SwiftPM release 编译壳 → swiftc 编译引擎 → 组装 dist/ClamAwake.app → ad-hoc 签名并自检
scripts/make-dmg.sh     # 先跑 build-app.sh → 组装 App + /Applications 符号链接 → UDZO DMG → hdiutil verify
```

- `build-app.sh` 四步：① `swift build --package-path shell -c release`；② 组装 `.app`（`Contents/MacOS/ClamAwake`、图标、引擎入 `Contents/Resources/vd-engine`）；③ 写入 `Info.plist`（bundle id `com.clamawake.app`、`LSUIElement=true`、最低系统 macOS 14.0、版本取自 `APP_VERSION`/`CFBundleVersion`）；④ `codesign --force --sign -` 分别签引擎与 app，再 `codesign --verify --deep --strict`。
- `make-dmg.sh` 产出 `dist/ClamAwake.dmg`（卷名 ClamAwake，内含 app 与 Applications 快捷方式）并校验。
- 不产生任何第三方依赖（无 SwiftPM 外部包、无 Sparkle）；`dist/`、`构建/` 不入库。

## 2. 版本同步与版本闸

**三处同步**（发版前必须一致）：

1. `src/vd-engine.swift` 的 `engineVersion`（当前 `0.3.11`）——`vd-engine version` 的机器读数；
2. `scripts/build-app.sh` 的 `APP_VERSION`（`0.3.11`）与 `CFBundleVersion`（`11`）；
3. `shell/Sources/ClamAwake/ClamAwakeApp.swift` 菜单版本文字（`ClamAwake v0.3.11`）。

**版本闸**：`build-app.sh` 构建前 grep 引擎版本与 `APP_VERSION` 对比，不一致直接中止（0.3.8 实装，堵「bump 漏引擎」）。注意闸只覆盖 ①↔②的 `APP_VERSION`；`CFBundleVersion` 与菜单文字仍需人工同步（发版前用 `docs/ACCEPTANCE.md` §1 的静态命令核对）。
**当前状态**：0.3.11 已 bump 四值（engineVersion / APP_VERSION / CFBundleVersion 11 / 菜单文字），构建通过并产出 0.3.11 的 `dist/ClamAwake.app`（最终 `AgentReadme` 重建后 `readme | grep -c 自动停止`=5、`__usage_probe__` exit 2）；`dist/ClamAwake.dmg` 尚未重建。

## 3. 签名与首次打开

- 当前为 **ad-hoc 签名**（`codesign --sign -`，无 Developer ID、未启用 Hardened Runtime、未公证）。
- 用户分发路径：下载 DMG → 拖入 `/Applications` → **右键 ClamAwake → 打开**（首次绕过 Gatekeeper 对未签名应用的拦截）；macOS 15+ 也可能需要在「系统设置 → 隐私与安全性」里允许。
- 不要指导用户用 `xattr -d com.apple.quarantine` 清隔离标记；不要宣称「已公证 / 无拦截」。正式签名公证属候选⑤（见 §6）。

## 4. `install.sh` 行为（单命令安装/换装）

用法：`curl -fsSL https://github.com/zhangweijian97/ClamAwake/releases/latest/download/install.sh | sh`（从最新 Release 取 DMG）；测试/离线用 `sh scripts/install.sh <本地 DMG 路径>`。

1. **取包**：无参数时下载 `releases/latest/download/ClamAwake.dmg`；带本地路径则校验文件存在。
2. **记录换装前状态**：若 `ClamAwake` 在跑且二进制存在，读 `status` 的 `protecting=yes` 记为 `WAS_PROTECTING`。
3. **两拍授权预告**：若退出时撤闸（`sleep_guard=on`）或换装后恢复补闸（`mode=battery` + 换装前在保活 + `sleep_guard=off`）会弹窗，首跑只输出 `needs_user_auth=yes`/`prompt_text=` 并以退出码 5 结束；转达后 5 分钟内重跑才执行。标记写 `com.clamawake.app` 域的 `authAnnouncedAt`（int 秒）与 `authAnnouncedAction=start`；用毕删除。
4. **退出旧版**：`osascript quit app "ClamAwake"`，最多等 30s；未退则打 SIGTERM 兜底继续安装。
5. **换装**：挂载 DMG 只读，`cp -R` 到 `/Applications/ClamAwake.app`，卸载卷。
6. **恢复保活**：若 `WAS_PROTECTING=1`，执行新二进制 `start --wait`（电池档会再弹一次补闸授权）。
7. **落定等待**：轮询 `status`（最多 20 次 × 0.5s）直到：不在 `starting`；若 `phase=running` 且 `mode=battery`，还须等 `sleep_guard=on`（即等用户输完授权）；然后打印最终 status 并输出 `readme`。

注意：无参数运行 `install.sh` 会装 `releases/latest` 对应的版本；**当前 latest 是 v0.3.10，且该 Release 只有 `ClamAwake-0.3.10.zip` 资产（没有 `install.sh`、没有 `ClamAwake.dmg`）**——在 0.3.11 发版补齐资产前，`releases/latest/download/install.sh` 与 DMG 下载链路不可用；发 0.3.11 时须同时上传 `ClamAwake.dmg` 与 `install.sh`。本地测试必须传本地 DMG 路径，避免降级/404。

## 5. 发版步骤（动作序）

1. **bump 三处**（engineVersion、APP_VERSION+CFBundleVersion、菜单文字）→ commit（只提交本次相关路径）；
2. **构建**：`scripts/make-dmg.sh`（bump 之后再构建，产物不早于源码；`build-app.sh` 的版本闸须通过）；
3. **冒烟**：`dist/ClamAwake.app/Contents/Resources/vd-engine version`、`PlistBuddy` 读 Info.plist 版本、挂载 DMG 核对其中 app 版本；`ClamAwake readme | grep -c 自动停止` 应按当前文案为 5（纯本地输出）；`__usage_probe__` 验 usage/退出码 2（不要无参数启动构建产物，会起第二实例挂住）；按 [ACCEPTANCE.md](ACCEPTANCE.md) 跑单测与集成测试（15 例 / 98 项）；
4. **推送与发布**：`git push` → `git tag -a vX.Y.Z` → push tag → `gh release create vX.Y.Z dist/ClamAwake.dmg scripts/install.sh --title "vX.Y.Z" --notes-file <notes>`（稳定版不勾 pre-release；保证 `ClamAwake.dmg` 与 `install.sh` 两个附件都在，供 latest 下载链路使用）；
5. **换装**：`sh scripts/install.sh dist/ClamAwake.dmg`（带本地路径先验证，或从 Release 安装）→ 核对 `/Applications` 的 `vd-engine version`、`Info.plist`、`status` 与 `resumeKeepAliveOnLaunch` 恢复结果；
6. **Known Issues**：按惯例在旧 Release 页补现象/影响面/缓解/修复版指向（若涉及旧版缺陷）。

发版前检查：`git status` 确认没有把 `dist/`、构建产物、测试临时文件带进 commit；`git diff` 核对是否误改代码/调查/设计 2026-12-28；发版说明写清「过夜验证待做」等真实状态（若未做，不得写成已验证）。

## 6. 已知边界与后续路线

- **未公证、无自动更新**：当前无 Apple Developer Program / Developer ID 证书 / 公证凭据（项目文本与本机当前钥匙串均无证据）；无 Sparkle 或更新 feed；用户需手动重新下载安装。
- **候选⑤「公证签名分发＋后台自动更新」本期不吸收**：依赖付费 Apple Developer 账号、Developer ID Application/Installer 证书、notarytool 凭据、Sparkle 依赖与签名更新 feed，属账号/身份与发布决策而非纯工程实现；且半成品更新器（无稳定签名身份）比没有更差。
- **后续路线**：待用户决定是否投入 Apple Developer Program 后另立两张卡——①签名与公证分发（Developer ID、Hardened Runtime、notarytool + stapler、签名 DMG/PKG、去掉首次右键、Gatekeeper 实测）；②自动更新（锁定 Sparkle 版本/校验和、Ed25519 密钥、独立签名 feed、频道校验、退出安装与回退）。
- 若引入 root 特权恢复服务（`goal-18b9e3`），同样依赖 Developer ID + 公证，届时与 ⑤ 一并决策；本期保持 ad-hoc + 手动 DMG/`install.sh` 分发，并如实说明首次右键。
- 当前 Release 资产现状（2026-12-28 只读核对）：Latest = v0.3.10，资产仅 `ClamAwake-0.3.10.zip`；v0.3.8 资产为 `ClamAwake.dmg` + `install.sh`。发 0.3.11 前应修复资产清单一致性。
