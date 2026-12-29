import XCTest
import ClamAwakeGateCore
@testable import ClamAwake

/// 控制器状态机（§4.2–§4.6、§5.2）：两拍/确认窗/取消/超时/替换/失效复验、desired 自动恢复门、
/// 租约失联重连与回滚、自动停止 release/重试、quit 语义、维护窗口安装/adopt/卸载。
/// 全部注入 fake：不碰真实 pmset、系统目录、真实 XPC、真实 NSAlert。
final class GateStateTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ControlAuth.consume()
    }

    override func tearDown() {
        ControlAuth.consume()
        super.tearDown()
    }

    private func makeWorld(serviceState: GateServiceState = .ready, gateOn: Bool = false) -> GateTestWorld {
        GateTestWorld(serviceState: serviceState, gateOn: gateOn)
    }

    private func stateReply(desired: Bool, leaseHeld: Bool = false) -> GateReply {
        GateReply(ok: true, leaseHeld: leaseHeld, leaseCount: leaseHeld ? 1 : 0,
                  gateOn: false, gateOwned: false, desired: desired)
    }

    private func runningBattery(_ w: GateTestWorld, leased: Bool = false) {
        w.host.keepAliveMode = .battery
        w.host.keepAliveOn = true
        w.host.isProtecting = true
        w.client.leaseHeld = leased
    }

    // MARK: - 两拍首拍（GateController.authPreviewReply）

    func testCLIStartFirstPitPreviewAndSecondPitConsume() {
        let w = makeWorld(serviceState: .ready)
        w.host.keepAliveOn = false
        w.host.isProtecting = false
        w.host.preflightOK = true
        let preview = w.controller.authPreviewReply(for: "start")
        XCTAssertNotNil(preview)
        XCTAssertTrue(preview!.hasPrefix(ControlAuth.needsUserAuthPrefix))
        XCTAssertTrue(preview!.contains("确认窗"))
        XCTAssertTrue(preview!.contains("无需输入管理员密码"))
        XCTAssertTrue(ControlAuth.announced(for: "start"))
        // 第二拍：消费标记放行（不执行、不弹窗）
        XCTAssertNil(w.controller.authPreviewReply(for: "start"))
        XCTAssertFalse(ControlAuth.announced(for: "start"))
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        // 另一条命令不蹭旧预告
        _ = w.controller.authPreviewReply(for: "stop")
        XCTAssertNil(w.controller.authPreviewReply(for: "stop"), "stop 无闸可撤不应预告")
    }

    func testFallbackPreviewUsesAdminPasswordWording() {
        let w = makeWorld(serviceState: .notInstalled)
        w.host.keepAliveMode = .battery
        w.host.keepAliveOn = false
        w.host.isProtecting = false
        w.host.preflightOK = true
        let preview = w.controller.authPreviewReply(for: "start")
        XCTAssertNotNil(preview)
        XCTAssertTrue(preview!.contains("管理员授权窗"))
        XCTAssertTrue(preview!.contains("输密码以允许合盖不睡眠"))
        XCTAssertFalse(preview!.contains("无需输入管理员密码"))
    }

    func testPreflightRefusalClearsAnnouncementAndNeverPreviews() {
        let w = makeWorld(serviceState: .ready)
        w.host.keepAliveOn = false
        w.host.isProtecting = false
        w.host.preflightOK = false
        ControlAuth.announce(for: "start")
        XCTAssertNil(w.controller.authPreviewReply(for: "start"), "预检拒开不进两拍")
        XCTAssertFalse(ControlAuth.announced(for: "start"), "旧标记必须清掉")
    }

    func testTwoPitCoversModeAndQuitWhenGateChanges() {
        // 服务模式运行中：mode plugged / quit 首拍预告，第二拍消费放行；无闸时 mode plugged 不预告
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        let modePreview = w.controller.authPreviewReply(for: "mode plugged")
        XCTAssertNotNil(modePreview)
        XCTAssertTrue(modePreview!.contains("确认窗"))
        XCTAssertTrue(modePreview!.contains("切换到只在充电时不睡"))
        XCTAssertNil(w.controller.authPreviewReply(for: "mode plugged"))
        let quitPreview = w.controller.authPreviewReply(for: "quit")
        XCTAssertNotNil(quitPreview)
        XCTAssertTrue(quitPreview!.contains("退出 ClamAwake"))
        XCTAssertNil(w.controller.authPreviewReply(for: "quit"))
        // mode battery 保护中且未持租约 → 预告
        let w2 = makeWorld(serviceState: .ready, gateOn: false)
        w2.host.keepAliveMode = .plugged
        w2.host.keepAliveOn = true
        w2.host.isProtecting = true
        w2.client.leaseHeld = false
        let batteryPreview = w2.controller.authPreviewReply(for: "mode battery")
        XCTAssertNotNil(batteryPreview)
        XCTAssertTrue(batteryPreview!.contains("确认窗"))
    }

    // MARK: - 开启：菜单免确认 / CLI 确认窗允许、取消、超时、复验失败

    func testMenuStartHoldAppliesWithoutConfirm() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.controller.handleEnteredRunning(source: .menu)
        XCTAssertTrue(w.presenter.requests.isEmpty, "菜单来源不弹确认窗")
        XCTAssertEqual(w.client.holdCalls, ["menu:start"])
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.controller.pendingLabel, "")
        XCTAssertEqual(w.controller.desiredLabel, "yes")
        XCTAssertTrue(w.logsMatching("gate-write path=service action=hold source=menu result=applied").count == 1)
        XCTAssertEqual(w.host.finishStopCalls, 0)
    }

    func testCLIStartConfirmAllowApplies() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.controller.handleEnteredRunning(source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        XCTAssertEqual(w.presenter.pendingRequest?.intent.command, .start)
        XCTAssertEqual(w.controller.pendingLabel, "confirm")
        XCTAssertTrue(w.client.holdCalls.isEmpty, "允许前不得发 hold")
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.client.holdCalls, ["cli:start"])
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.controller.pendingLabel, "")
        XCTAssertTrue(w.logsMatching("gate-confirm action=hold source=start result=allowed").count == 1)
        XCTAssertTrue(w.logsMatching("gate-write path=service action=hold source=cli result=applied").count == 1)
        XCTAssertEqual(w.host.finishStopCalls, 0)
    }

    func testCLIStartCancelAndTimeoutRollBack() {
        for result in ["cancel", "timeout"] {
            let w = makeWorld(serviceState: .ready)
            runningBattery(w)
            w.controller.handleEnteredRunning(source: .cli)
            pumpRunLoop()
            if result == "cancel" { w.presenter.cancel() } else { w.presenter.timeout() }
            pumpRunLoop()
            XCTAssertTrue(w.client.holdCalls.isEmpty)
            XCTAssertEqual(w.host.finishStopCalls, 1, "开启回滚 finishStop")
            XCTAssertEqual(w.controller.lastResult, result == "cancel" ? .cancelled : .timeout)
            XCTAssertFalse(w.controller.leaseHeld)
            XCTAssertFalse(w.gateOn)
            XCTAssertEqual(w.controller.pendingLabel, "")
            XCTAssertTrue(w.logsMatching("gate-confirm action=hold source=start result=\(result)").count == 1)
            XCTAssertTrue(w.logsMatching("gate-write path=service action=hold source=cli result=\(result)").count == 1)
        }
    }

    func testAllowThenRevalidateFailsWhenModeSwitchedToPlugged() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.controller.handleEnteredRunning(source: .cli)
        pumpRunLoop()
        // 确认窗等待期间用户切到 plugged：允许后复验不满足，不发 XPC、不误杀 plugged 保活
        w.host.keepAliveMode = .plugged
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertEqual(w.controller.lastResult, .cancelled)
        XCTAssertEqual(w.host.finishStopCalls, 0)
        XCTAssertTrue(w.logsMatching("gate-write path=service action=hold source=cli result=cancelled").count == 1)
    }

    func testModeSwitchCancelsPendingHoldWithoutRollback() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.controller.handleEnteredRunning(source: .cli)
        pumpRunLoop()
        XCTAssertNotNil(w.controller.currentConfirmRequest)
        w.controller.requestMode(.plugged, source: .menu)
        pumpRunLoop()
        XCTAssertEqual(w.host.finishStopCalls, 0, "mode 切换取消 hold 确认时沿用保护，不滚")
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertEqual(w.host.appliedModes, [.plugged])
        XCTAssertTrue(w.client.releaseCalls.contains("menu:mode plugged"), "服务模式仍发 release-sweep 清 desired")
        XCTAssertTrue(w.logsMatching("gate-confirm action=hold source=start result=cancelled").count == 1)
        XCTAssertNil(w.controller.lastResult)
    }

    func testCLIStartHoldFailureAfterReadyDoesNotFallbackToPassword() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.client.holdReply = GateReply(ok: false, errorCode: "gate_write_failed", message: "pmset failed", leaseHeld: false, desired: false)
        w.client.autoCompleteHold = true
        w.controller.handleEnteredRunning(source: .menu)
        pumpRunLoop()
        XCTAssertEqual(w.host.finishStopCalls, 1, "开启失败回滚保活")
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertEqual(w.controller.serviceState, .unavailable, "hold 失败后下次入口回退")
        XCTAssertTrue(w.fallback.setCalls.isEmpty, "已进入服务 RPC 失败不回退弹密码窗")
        XCTAssertFalse(w.gateOn)
    }

    func testResumeHoldSourceIsResumeAndNoConfirm() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.client.stateReply = stateReply(desired: true)
        let evaluated = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(evaluated.decision, .allowBattery)
        XCTAssertEqual(w.controller.resumeTicket?.mode, .battery)
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertTrue(w.presenter.requests.isEmpty, "启动恢复不弹确认窗")
        XCTAssertEqual(w.client.holdCalls, ["resume"])
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertNil(w.controller.resumeTicket, "许可票据消费一次后清空")
    }

    // MARK: - 回退路径（osascript）：成功免确认 / 取消回滚

    func testFallbackHoldSuccessAppliesWithoutConfirm() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: false)
        runningBattery(w)
        // 启动恢复评估为 fallback（battery）→ 票据允许 osascript 回退路径（系统密码窗即授权）
        let evaluated = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(evaluated.decision, .fallback)
        w.controller.handleEnteredRunning(source: .resume)
        XCTAssertTrue(w.presenter.requests.isEmpty, "回退路径不弹 App 确认窗（系统密码窗即授权）")
        XCTAssertEqual(w.fallback.setCalls, [true])
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertTrue(w.logsMatching("gate-write path=osascript action=hold source=resume result=applied").count == 1)
        XCTAssertNil(w.controller.resumeTicket)
    }

    func testFallbackHoldCancelRollsBackStart() {
        let w = makeWorld(serviceState: .unavailable, gateOn: false)
        runningBattery(w)
        w.fallback.cancelNext = true
        w.controller.handleEnteredRunning(source: .menu)
        XCTAssertEqual(w.fallback.setCalls, [true])
        XCTAssertEqual(w.host.finishStopCalls, 1, "开启取消回滚保活")
        XCTAssertEqual(w.controller.lastResult, .cancelled)
        XCTAssertTrue(w.logsMatching("gate-write path=osascript action=hold source=menu result=cancelled").count == 1)
        XCTAssertFalse(w.gateOn)
    }

    // MARK: - 关闭：取消保持运行 / 允许落定 / 无闸直停 + sweep

    func testStopConfirmCancelKeepsRunningAndGate() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.controller.requestStop(source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        XCTAssertEqual(w.presenter.pendingRequest?.intent.command, .stop)
        w.presenter.cancel()
        pumpRunLoop()
        XCTAssertEqual(w.host.finishStopCalls, 0)
        XCTAssertTrue(w.client.releaseCalls.isEmpty)
        XCTAssertEqual(w.controller.lastResult, .cancelled)
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertTrue(w.gateOn)
        XCTAssertTrue(w.logsMatching("gate-write path=service action=release source=cli result=cancelled").count == 1)
    }

    func testStopConfirmAllowReleasesThenFinishesStop() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.controller.requestStop(source: .cli)
        pumpRunLoop()
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.client.releaseCalls, ["cli:stop"])
        XCTAssertEqual(w.host.finishStopCalls, 1)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertFalse(w.gateOn)
        XCTAssertFalse(w.controller.leaseHeld)
        XCTAssertEqual(w.controller.desiredLabel, "no")
    }

    func testStopWithoutGateDirectlyStopsAndSweepsDesiredInServiceMode() {
        let w = makeWorld(serviceState: .ready, gateOn: false)
        runningBattery(w)
        w.controller.requestStop(source: .menu)
        pumpRunLoop()
        XCTAssertEqual(w.host.finishStopCalls, 1)
        XCTAssertEqual(w.client.releaseCalls, ["menu:stop"], "无闸可撤也发 release-sweep 清 desired")
        XCTAssertNil(w.controller.lastResult, "无闸可撤的 stop 不是闸操作终态")
        XCTAssertTrue(w.presenter.requests.isEmpty)
    }

    func testStopFallbackCancelViaOsascript() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: true)
        runningBattery(w)
        w.fallback.cancelNext = true
        w.controller.requestStop(source: .menu)
        pumpRunLoop()
        XCTAssertEqual(w.fallback.setCalls, [false])
        XCTAssertEqual(w.host.finishStopCalls, 0, "取消关闭不生效：保活继续")
        XCTAssertEqual(w.controller.lastResult, .cancelled)
        XCTAssertTrue(w.logsMatching("gate-write path=osascript action=release source=menu result=cancelled").count == 1)
    }

    // MARK: - mode 两拍

    func testModePluggedCancelKeepsModeAndGate() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.controller.requestMode(.plugged, source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        w.presenter.cancel()
        pumpRunLoop()
        XCTAssertTrue(w.host.appliedModes.isEmpty, "整档换档不生效")
        XCTAssertEqual(w.host.keepAliveMode, .battery)
        XCTAssertEqual(w.host.finishStopCalls, 0)
        XCTAssertTrue(w.gateOn)
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertEqual(w.controller.lastResult, .cancelled)
    }

    func testModePluggedAllowReleasesThenCommitsMode() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.controller.requestMode(.plugged, source: .cli)
        pumpRunLoop()
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.client.releaseCalls, ["cli:mode plugged"])
        XCTAssertEqual(w.host.appliedModes, [.plugged])
        XCTAssertFalse(w.gateOn)
        XCTAssertTrue(w.host.keepAliveOn, "plugged 档保活继续")
        XCTAssertEqual(w.controller.lastResult, .applied)
    }

    func testModeBatteryHoldThenCommitMode() {
        let w = makeWorld(serviceState: .ready, gateOn: false)
        w.host.keepAliveMode = .plugged
        w.host.keepAliveOn = true
        w.host.isProtecting = true
        w.controller.requestMode(.battery, source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        XCTAssertEqual(w.presenter.pendingRequest?.intent.command, .modeBattery)
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.client.holdCalls, ["cli:mode battery"])
        XCTAssertEqual(w.host.appliedModes, [.battery])
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.controller.lastResult, .applied)
    }

    func testModeChangeCancelsPendingReleaseConfirm() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.controller.requestStop(source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        // 待确认 stop 期间切 mode plugged：旧确认取消（cancelled），再按 plugged 规则重新判定
        w.controller.requestMode(.plugged, source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 2, "新确认替换旧确认")
        XCTAssertEqual(w.presenter.pendingRequest?.intent.command, .modePlugged)
        XCTAssertTrue(w.logsMatching("gate-confirm action=release source=stop result=cancelled").count == 1)
        XCTAssertEqual(w.host.finishStopCalls, 0)
    }

    // MARK: - quit

    func testQuitCancelDoesNotTerminate() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        XCTAssertFalse(w.controller.requestQuit(source: .cli), "需撤闸时第二拍返回快照不立即退")
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        XCTAssertEqual(w.presenter.pendingRequest?.intent.command, .quit)
        w.presenter.cancel()
        pumpRunLoop()
        XCTAssertEqual(w.host.terminateCalls, 0)
        XCTAssertEqual(w.controller.lastResult, .cancelled)
        XCTAssertTrue(w.gateOn)
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertEqual(w.host.finishStopCalls, 0)
    }

    func testQuitTimeoutDoesNotTerminate() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        XCTAssertFalse(w.controller.requestQuit(source: .cli))
        pumpRunLoop()
        w.presenter.timeout()
        pumpRunLoop()
        XCTAssertEqual(w.host.terminateCalls, 0)
        XCTAssertEqual(w.controller.lastResult, .timeout)
        XCTAssertTrue(w.gateOn)
    }

    func testQuitAllowReleasesThenTerminatesAndSkipsSecondRelease() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        XCTAssertFalse(w.controller.requestQuit(source: .cli))
        pumpRunLoop()
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.client.releaseCalls, ["cli:quit"])
        XCTAssertEqual(w.host.terminateCalls, 1)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertFalse(w.gateOn)
        // 允许后进入终止链：不再二次 release
        var completed = false
        w.controller.prepareForTermination { completed = true }
        XCTAssertTrue(completed)
        XCTAssertEqual(w.client.releaseCalls, ["cli:quit"])
    }

    func testQuitFallbackNeedsNoConfirmAndUsesLegacyTermination() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: true)
        runningBattery(w)
        XCTAssertTrue(w.controller.requestQuit(source: .cli), "回退模式沿用 0.3.11 终止链")
        pumpRunLoop()
        XCTAssertTrue(w.presenter.requests.isEmpty, "回退 quit 不走确认窗")
        var completed = false
        w.controller.prepareForTermination { completed = true }
        XCTAssertTrue(completed)
        XCTAssertEqual(w.fallback.setCalls, [false])
        XCTAssertFalse(w.gateOn)
    }

    func testQuitWithoutGateTerminatesAndSweepsDesired() {
        let w = makeWorld(serviceState: .ready, gateOn: false)
        w.host.keepAliveMode = .plugged
        w.host.keepAliveOn = true
        w.host.isProtecting = true
        XCTAssertTrue(w.controller.requestQuit(source: .cli), "无闸可退直接终止")
        var completed = false
        w.controller.prepareForTermination { completed = true }
        XCTAssertTrue(completed)
        XCTAssertEqual(w.client.releaseCalls, ["termination:quit"], "无闸退也清 desired")
        XCTAssertTrue(w.presenter.requests.isEmpty)
    }

    // MARK: - 自动停止 / 引擎收尾

    func testAutoStopReleaseRetriesOnceThenApplies() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        w.client.leaseHeld = true
        w.client.releaseReplyQueue = [
            GateReply(ok: false, errorCode: "gate_clear_failed", message: "pmset 0 failed", leaseHeld: false, desired: false),
            GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: false, gateCleared: true),
        ]
        w.controller.performAutoStopRelease(reason: "countdown")
        pumpRunLoop(0.05)
        XCTAssertEqual(w.client.releaseCalls, ["auto:countdown"])
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertTrue(w.logsMatching("auto-release-failed").count == 1)
        XCTAssertTrue(waitUntil(timeout: 1.5) { w.client.releaseCalls.count == 2 && w.controller.lastResult == .applied })
        XCTAssertEqual(w.client.releaseCalls, ["auto:countdown", "auto:countdown"])
        XCTAssertFalse(w.gateOn)
        XCTAssertFalse(w.controller.leaseHeld)
        XCTAssertEqual(w.controller.pendingLabel, "")
    }

    func testAutoStopFallbackDoesNotCallRelease() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: true)
        w.controller.performAutoStopRelease(reason: "battery")
        XCTAssertTrue(w.client.releaseCalls.isEmpty, "回退模式保留旧边界：自动停止不自动撤闸")
        XCTAssertTrue(w.fallback.setCalls.isEmpty)
    }

    func testEngineInactiveReleasesOrSweepsInServiceMode() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        w.client.leaseHeld = true
        w.host.keepAliveMode = .battery
        w.host.keepAliveOn = false
        w.controller.handleEngineInactive()
        pumpRunLoop()
        XCTAssertEqual(w.client.releaseCalls, ["engine:engine-inactive"])
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertFalse(w.gateOn)
        // 无闸无租约的引擎退出 → sweep 清 desired
        let w2 = makeWorld(serviceState: .ready, gateOn: false)
        w2.controller.handleEngineInactive()
        pumpRunLoop()
        XCTAssertEqual(w2.client.releaseCalls, ["engine:engine-inactive"])
        XCTAssertEqual(w2.controller.lastResult, .applied, "引擎收尾也发 release-sweep 并如实记终态")
    }

    // MARK: - 残留清理

    func testClearResidualGateMenuReleasesViaService() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        w.controller.clearResidualGate(source: .menu)
        pumpRunLoop()
        XCTAssertEqual(w.client.releaseCalls, ["menu:residual"])
        XCTAssertFalse(w.gateOn)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertTrue(w.presenter.requests.isEmpty)
    }

    // MARK: - 启动恢复门（控制器现读 state）

    func testEvaluateResumeReadsDaemonDesiredEachTime() {
        let w = makeWorld(serviceState: .ready)
        w.host.keepAliveMode = .battery
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: false)
        let denied = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(denied.decision, .denyClear)
        XCTAssertEqual(denied.desired, false)
        XCTAssertEqual(w.controller.desiredLabel, "no")
        XCTAssertTrue(w.client.readStateCalls >= 1)
        // desired=true → allow（battery）
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: true)
        let allowed = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(allowed.decision, .allowBattery)
        XCTAssertEqual(allowed.desired, true)
        XCTAssertEqual(w.controller.desiredLabel, "yes")
        // 读取失败 → fail-closed（defer；不 hold、不弹窗）
        w.client.stateReply = nil
        let deferred = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(deferred.decision, .defer)
        XCTAssertNil(deferred.desired)
        XCTAssertEqual(w.controller.desiredLabel, "unknown")
        // 回退模式恒 unknown
        w.client.probeResult = .notInstalled
        let fallback = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(fallback.decision, .fallback)
        XCTAssertEqual(w.controller.desiredLabel, "unknown")
    }

    func testStatusRefreshProbesAndReadsDesiredWithoutTouchingLastResult() {
        let w = makeWorld(serviceState: .ready)
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: true)
        w.controller.refreshStatus()
        XCTAssertEqual(w.controller.serviceState, .ready)
        XCTAssertEqual(w.controller.desiredLabel, "yes")
        XCTAssertEqual(w.controller.pendingLabel, "")
        XCTAssertEqual(w.controller.lastResultLabel, "")
        XCTAssertEqual(w.controller.pendingStateLabel, "")
        // 探测失败 → unavailable，desired unknown
        w.client.probeResult = .unavailable
        w.controller.refreshStatus()
        XCTAssertEqual(w.controller.serviceState, .unavailable)
        XCTAssertEqual(w.controller.desiredLabel, "unknown")
        XCTAssertTrue(w.logsMatching("gate-service state=ready").count == 1)
        XCTAssertTrue(w.logsMatching("gate-service state=unavailable").count == 1)
        XCTAssertTrue(w.logsMatching("gate-desired value=true").count == 1)
    }

    // MARK: - 租约失联重连（须 desired=true）/ 回滚

    func testLeaseLostReconnectsWhenDesiredTrue() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: true)
        w.client.holdReply = GateReply(ok: true, leaseHeld: true, leaseCount: 1, gateOn: true, gateOwned: true, desired: true)
        w.client.simulateLeaseLost()
        XCTAssertEqual(w.controller.pendingLabel, "apply")
        XCTAssertTrue(waitUntil(timeout: 2.0) { w.controller.lastResult == .applied && w.controller.leaseHeld })
        XCTAssertEqual(w.client.holdCalls, ["reconnect"])
        XCTAssertEqual(w.host.finishStopCalls, 0, "重连成功保活继续")
        XCTAssertTrue(w.gateOn)
        XCTAssertTrue(w.logsMatching("gate-lease-restored").count == 1)
        XCTAssertEqual(w.controller.pendingLabel, "")
    }

    func testLeaseLostWithDesiredFalseRollsBack() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: false)
        w.client.simulateLeaseLost()
        XCTAssertTrue(waitUntil(timeout: 2.0) { w.host.finishStopCalls == 1 && w.controller.lastResult == .failed })
        XCTAssertTrue(w.client.holdCalls.isEmpty, "desired=false 绝不重发 hold")
        XCTAssertTrue(w.logsMatching("gate-lease-lost action=rollback").count == 1)
        XCTAssertEqual(w.host.notifications.count, 1)
        XCTAssertFalse(w.gateOn)
        XCTAssertTrue(w.client.releaseCalls.contains("reconnect:rollback"), "尽力显式 release 清 desired")
        XCTAssertEqual(w.controller.pendingLabel, "")
    }

    func testLeaseLostRetriesProbeThenRestores() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.client.probeQueue = [.unavailable]
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: true)
        w.client.holdReply = GateReply(ok: true, leaseHeld: true, leaseCount: 1, gateOn: true, gateOwned: true, desired: true)
        w.client.simulateLeaseLost()
        XCTAssertTrue(waitUntil(timeout: 2.5) { w.controller.leaseHeld && w.controller.lastResult == .applied })
        XCTAssertEqual(w.client.holdCalls, ["reconnect"])
        XCTAssertEqual(w.logsMatching("gate-lease-restored").count, 1)
        XCTAssertEqual(w.host.finishStopCalls, 0)
    }

    func testStopDuringReconnectCancelsIt() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: true)
        w.client.simulateLeaseLost()
        XCTAssertEqual(w.controller.pendingLabel, "apply")
        w.host.keepAliveOn = true
        w.controller.requestStop(source: .menu)
        pumpRunLoop(0.6)
        XCTAssertTrue(w.client.holdCalls.isEmpty, "stop 后不再重连 hold")
        XCTAssertEqual(w.host.finishStopCalls, 1, "释放成功停保活")
        XCTAssertEqual(w.client.releaseCalls, ["menu:stop"])
    }

    // MARK: - in-app 安装 / 修复 / 卸载（经管理员授权脚本 + adopt hold）

    func testInstallAdoptsExistingFallbackGateAndHolds() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: true)
        runningBattery(w)
        var capturedScript = ""
        w.adminHandler = { script, completion in
            capturedScript = script
            w.client.probeResult = .ready
            w.client.stateReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0, gateOn: true, gateOwned: true, desired: true)
            completion(0, "gate_install=ok")
        }
        w.controller.installService(repair: false)
        XCTAssertTrue(waitUntil(timeout: 2.0) { w.logsMatching("gate-install result=ok").count == 1 })
        XCTAssertTrue(capturedScript.contains("install --in-app --app"))
        XCTAssertTrue(capturedScript.contains("--was-gate-on 0"), "保护中且闸在（osascript 闸）不算残留")
        XCTAssertTrue(capturedScript.contains("--desired 1"), "电池档保护且闸在 → 接续 desired")
        XCTAssertTrue(capturedScript.contains("with administrator privileges"))
        XCTAssertEqual(w.client.holdCalls, ["maintenance"], "安装后 adopt hold 接管")
        XCTAssertTrue(w.controller.leaseHeld)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertEqual(w.host.finishStopCalls, 0)
        XCTAssertTrue(w.logsMatching("gate-adopt result=ok").count == 1)
        XCTAssertFalse(w.controller.maintenance)
    }

    func testInstallCancelledLeavesProtectionIntact() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: true)
        runningBattery(w)
        w.adminHandler = { _, completion in completion(1, "execution error: User canceled. (-128)") }
        w.controller.installService(repair: true)
        XCTAssertTrue(waitUntil(timeout: 2.0) { w.logsMatching("gate-install result=cancelled").count == 1 })
        XCTAssertEqual(w.host.finishStopCalls, 0, "授权取消未改动，保活不受影响")
        XCTAssertEqual(w.host.notifications.last?.body, "已取消，未改动")
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertFalse(w.controller.maintenance)
        XCTAssertTrue(w.gateOn)
    }

    func testInstallFailureAfterServiceLostRollsBack() {
        let w = makeWorld(serviceState: .notInstalled, gateOn: false)
        runningBattery(w)
        w.adminHandler = { _, completion in
            w.gateOn = false
            completion(1, "gate-service: daemon bootstrap failed")
        }
        w.controller.installService(repair: false)
        XCTAssertTrue(waitUntil(timeout: 2.0) { w.logsMatching("gate-install result=failed").count == 1 })
        XCTAssertEqual(w.host.finishStopCalls, 1, "闸已丢 → 回滚保活")
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertFalse(w.controller.maintenance)
        XCTAssertEqual(w.host.notifications.last?.title.contains("停止保活") ?? false, true)
    }

    func testUninstallPluggedRunsScriptWithResidualFlag() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        w.host.keepAliveMode = .plugged
        w.host.keepAliveOn = true
        w.host.isProtecting = true
        var capturedScript = ""
        w.adminHandler = { script, completion in
            capturedScript = script
            w.client.probeResult = .notInstalled
            completion(0, "gate_install=ok")
        }
        w.controller.uninstallService()
        XCTAssertTrue(waitUntil(timeout: 2.0) { w.logsMatching("gate-install result=ok").count == 1 })
        XCTAssertTrue(capturedScript.contains("uninstall --was-gate-on 1"), "残留闸由 --was-gate-on 清")
        XCTAssertEqual(w.controller.serviceState, .notInstalled)
        XCTAssertEqual(w.controller.desiredLabel, "unknown")
        XCTAssertEqual(w.host.finishStopCalls, 0, "plugged 保护不被打断")
    }

    // MARK: - 确认窗自动应答（TestEnvironment 注入的同一结果分支；不弹真实窗口）

    func testConfirmDialogAutoAnswerMapsToResults() {
        for (auto, expected) in [(GateConfirmAutoAnswer.allow, GateConfirmResult.allowed),
                                 (.cancel, .cancelled), (.timeout, .timeout)] {
            let dialog = GateConfirmDialog(autoAnswer: auto)
            let intent = GateIntent(kind: .hold, command: .start, reason: "start", requestText: "start", source: .cli)
            let request = GateConfirmRequest(intent: intent, requestText: "start", source: .cli)
            var got: GateConfirmResult?
            dialog.present(request) { got = $0 }
            XCTAssertTrue(waitUntil(timeout: 0.5) { got != nil })
            XCTAssertEqual(got, expected)
            XCTAssertEqual(request.action, "hold")
            XCTAssertEqual(request.command, .start)
            XCTAssertEqual(request.source, .cli)
        }
    }

    func testConfirmCopyMatchesRequestTextForToggle() {
        let intent = GateIntent(kind: .release, command: .stop, reason: "stop", requestText: "toggle", source: .cli)
        let request = GateConfirmRequest(intent: intent, source: .cli)
        XCTAssertEqual(request.requestText, "toggle")
        XCTAssertEqual(request.action, "release")
        let copy = GatePolicy.confirmCopy(for: intent)
        XCTAssertTrue(copy.message.contains("ClamAwake toggle"))
    }

    // MARK: - 安装命令构造（纯函数）

    func testInstallAndUninstallCommandConstruction() {
        let install = GateController.buildInstallCommand(
            appPath: "/Applications/ClamAwake.app",
            scriptPath: "/tmp/My App/gate-service.sh",
            wasGateOn: true, desired: false)
        XCTAssertEqual(install, "'/tmp/My App/gate-service.sh' install --in-app --app '/Applications/ClamAwake.app' --was-gate-on 1 --desired 0")
        let uninstall = GateController.buildUninstallCommand(scriptPath: "/x/gate-service.sh", wasGateOn: false)
        XCTAssertEqual(uninstall, "'/x/gate-service.sh' uninstall --was-gate-on 0")
        // 单引号路径安全转义
        XCTAssertEqual(GateController.shellSingleQuote("a'b"), "'a'\\''b'")
        let apple = GateController.buildAdminAppleScript(command: install, prompt: "需要权限")
        XCTAssertTrue(apple.hasPrefix("do shell script \""))
        XCTAssertTrue(apple.contains("with administrator privileges with prompt \"需要权限\""))
        XCTAssertTrue(GateController.isAdminCancelled("execution error: User canceled. (-128)"))
        XCTAssertTrue(GateController.isAdminCancelled("用户已取消"))
        XCTAssertFalse(GateController.isAdminCancelled("daemon bootstrap failed"))
    }
    // MARK: - 评审 C-2：.resume 在 hold 前重核 desired / 票据绑定 / 重试重新评估

    func testResumeHoldDeniedWhenDesiredBecomesFalseAtHoldTime() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.client.stateReply = stateReply(desired: true)
        let evaluated = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(evaluated.decision, .allowBattery)
        // 评估放行后、进入 running 前 desired 变为 false（root state 被显式撤销）
        w.client.stateReply = stateReply(desired: false)
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertTrue(w.client.holdCalls.isEmpty, "desired=false 时 .resume 绝不发 hold")
        XCTAssertFalse(w.gateOn)
        XCTAssertEqual(w.host.finishStopCalls, 1, "battery 保护回滚 finishStop（并清本地 resume 键）")
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertTrue(w.logsMatching("resume-denied reason=desired-false").count == 1)
        XCTAssertTrue(w.logsMatching("gate-write").isEmpty)
        XCTAssertNil(w.controller.resumeTicket)
    }

    func testResumeHoldDeferredWhenDesiredUnknownAtHoldTime() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.client.stateReply = stateReply(desired: true)
        _ = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        w.client.stateReply = nil   // 现读 state 失败 → fail-closed
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertEqual(w.host.finishStopCalls, 1)
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertTrue(w.logsMatching("resume-deferred reason=desired-unknown").count == 1)
    }

    func testResumeAllowPluggedTicketCannotHoldAfterModeSwitchToBattery() {
        for desired in [false, true] {
            let w = makeWorld(serviceState: .ready)
            w.host.keepAliveMode = .plugged
            w.host.keepAliveOn = true
            w.host.isProtecting = true
            w.client.stateReply = stateReply(desired: desired)
            let evaluated = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
            XCTAssertEqual(evaluated.decision, .allowPlugged, "plugged 不涉闸，desired=\(desired) 允许恢复")
            XCTAssertEqual(w.controller.resumeTicket?.authorizesServiceBatteryHold, false)
            // 进入 running 前同用户把 keepAliveMode 改成 battery（C-2 攻击面）
            w.host.keepAliveMode = .battery
            w.controller.handleEnteredRunning(source: .resume)
            pumpRunLoop()
            XCTAssertTrue(w.client.holdCalls.isEmpty, "allowPlugged 票据不得用于 battery 服务 hold（desired=\(desired)）")
            XCTAssertFalse(w.gateOn)
            XCTAssertEqual(w.host.finishStopCalls, 1, "回滚保护并清 resume 键")
            XCTAssertEqual(w.controller.lastResult, .failed)
            let expected = desired ? "resume-denied reason=mode-changed" : "resume-denied reason=desired-false"
            XCTAssertTrue(w.logsMatching(expected).count == 1, "期望 \(expected)，实际 \(w.logs)")
            XCTAssertNil(w.controller.resumeTicket)
        }
    }

    func testResumeFallbackToReadyNeverServiceHolds() {
        let w = makeWorld(serviceState: .notInstalled)
        runningBattery(w)
        let evaluated = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(evaluated.decision, .fallback)
        // 引擎启动期间服务变 ready（C-2 场景 2）：不得转成服务路径无确认 hold
        w.client.probeResult = .ready
        w.client.stateReply = stateReply(desired: true)
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertTrue(w.client.holdCalls.isEmpty, "fallback→ready 不得走服务路径无确认 hold")
        XCTAssertTrue(w.presenter.requests.isEmpty)
        XCTAssertEqual(w.fallback.setCalls, [true], "仍走回退 osascript 路径（系统管理员密码窗）")
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertTrue(w.logsMatching("gate-write path=osascript action=hold source=resume result=applied").count == 1)
    }

    func testResumeAllowBatteryTicketNotUsedWhenServiceTurnedUnavailable() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.client.stateReply = stateReply(desired: true)
        let evaluated = w.controller.evaluateResume(localResumeKey: true, preflightOK: true)
        XCTAssertEqual(evaluated.decision, .allowBattery)
        // 到 running 时服务不可达（pid 变回退）→ allowBattery 票据不得用于回退无确认/或服务 hold
        w.client.probeResult = .unavailable
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertTrue(w.fallback.setCalls.isEmpty, "允许路径是 service，不能改走 osascript")
        XCTAssertEqual(w.host.finishStopCalls, 1)
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertTrue(w.logsMatching("resume-denied").count == 1)
    }

    func testResumeRetryReevaluatesAndDoesNotBypassDesired() {
        // 第一部分：控制器评估每次重读 state/mode，票据随之更新
        let w = makeWorld(serviceState: .ready)
        w.host.keepAliveMode = .plugged
        w.host.keepAliveOn = true
        w.host.isProtecting = true
        w.client.stateReply = stateReply(desired: true)
        XCTAssertEqual(w.controller.evaluateResume(localResumeKey: true, preflightOK: true).decision, .allowPlugged)
        w.host.keepAliveMode = .battery
        w.client.stateReply = stateReply(desired: true)
        XCTAssertEqual(w.controller.evaluateResume(localResumeKey: true, preflightOK: true).decision, .allowBattery)
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertEqual(w.client.holdCalls, ["resume"], "重评估后的有效票据才允许 hold")
        XCTAssertTrue(w.controller.leaseHeld)

        // 第二部分：StatusBar 的重试入口每次重新 evaluateResume（未知 desired defer → 变 false 即拒绝，不启动引擎）
        let suite = "ClamAwakeResumeRetry-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = defaults
        let oldKey = UserDefaults.standard.object(forKey: "resumeKeepAliveOnLaunch")
        UserDefaults.standard.set(true, forKey: "resumeKeepAliveOnLaunch")
        defer {
            if let oldKey { UserDefaults.standard.set(oldKey, forKey: "resumeKeepAliveOnLaunch") }
            else { UserDefaults.standard.removeObject(forKey: "resumeKeepAliveOnLaunch") }
        }
        let w2 = makeWorld(serviceState: .ready)
        w2.host.keepAliveMode = .battery
        w2.client.stateReply = nil   // 第一次重试：desired 未知 → defer（保留键、不启动）
        let bar = StatusBarController(gate: w2.controller)
        bar.attemptResumeStart(remainingRetries: 1, remainingServiceDefers: 0)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "resumeKeepAliveOnLaunch"), "desired 未知时保留本地键")
        XCTAssertTrue(w2.logsMatching("resume-deferred reason=desired-unknown").count == 1)
        XCTAssertTrue(w2.client.holdCalls.isEmpty)
        // 之后 desired 明确为 false，再走重试入口：重新评估 → denyClear，清键且不启动/hold
        w2.client.stateReply = stateReply(desired: false)
        bar.attemptResumeStart(remainingRetries: 0, remainingServiceDefers: 0)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "resumeKeepAliveOnLaunch"), "desired=false 清本地键")
        XCTAssertTrue(w2.logsMatching("resume-denied reason=desired-false").count == 1)
        XCTAssertTrue(w2.client.holdCalls.isEmpty)
        XCTAssertEqual(w2.host.finishStopCalls, 0)
    }

    // MARK: - 0.4.1（goal-0c75e0）：登录恢复遇掌闸服务冷启动

    func testResumeUnavailableDefersThenReadyAutoHoldsWithoutPasswordWindow() {
        let suite = "ClamAwakeResumeColdStart-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = defaults
        let oldKey = UserDefaults.standard.object(forKey: "resumeKeepAliveOnLaunch")
        UserDefaults.standard.set(true, forKey: "resumeKeepAliveOnLaunch")
        defer {
            if let oldKey { UserDefaults.standard.set(oldKey, forKey: "resumeKeepAliveOnLaunch") }
            else { UserDefaults.standard.removeObject(forKey: "resumeKeepAliveOnLaunch") }
        }
        let w = makeWorld(serviceState: .ready)
        w.host.keepAliveMode = .battery
        // 冷启动：服务暂不可达 → deferServiceUnavailable（defer 重试，不回退密码窗、不启动引擎）
        w.client.probeResult = .unavailable
        let bar = StatusBarController(gate: w.controller)
        bar.attemptResumeStart(remainingRetries: 0, remainingServiceDefers: 1)
        XCTAssertTrue(w.logsMatching("resume-deferred reason=service-unavailable").count == 1)
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertTrue(w.fallback.setCalls.isEmpty, "unavailable 不得退回 osascript 密码窗")
        XCTAssertFalse(w.host.keepAliveOn, "defer 不启动引擎")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "resumeKeepAliveOnLaunch"), "defer 保留本地键")
        // 服务就绪（daemon 拉起完成，desired=true）→ 重新评估后进入 running 自动 hold（服务路径，无密码窗）
        // （控制器层模拟进入 running，同既有用例；不拉真引擎）
        w.client.probeResult = .ready
        w.client.stateReply = stateReply(desired: true)
        XCTAssertEqual(w.controller.evaluateResume(localResumeKey: true, preflightOK: true).decision, .allowBattery)
        w.controller.handleEnteredRunning(source: .resume)
        pumpRunLoop()
        XCTAssertEqual(w.client.holdCalls, ["resume"], "服务就绪后自动 hold")
        XCTAssertTrue(w.fallback.setCalls.isEmpty)
        // 预算耗尽（服务始终 unavailable）→ fail-closed：只记录，不启动、不弹窗
        let w2 = makeWorld(serviceState: .ready)
        w2.host.keepAliveMode = .battery
        w2.client.probeResult = .unavailable
        let bar2 = StatusBarController(gate: w2.controller)
        bar2.attemptResumeStart(remainingRetries: 0, remainingServiceDefers: 0)
        XCTAssertTrue(w2.logsMatching("resume-failed reason=service-unavailable").count == 1)
        XCTAssertTrue(w2.client.holdCalls.isEmpty)
        XCTAssertTrue(w2.fallback.setCalls.isEmpty)
        XCTAssertFalse(w2.host.keepAliveOn)
    }

    /// 评审 I-2（0.4.1 复审）：走真实调度环（scheduleResumeRetry）验证 defer 消耗独立预算——
    /// 入口 retry 预算 1、defer 预算 2：3 次评估全发生在 defer 侧（2 次 deferred + 1 次 fail-closed），
    /// retry 预算不被 defer 消耗（修复前 3 次 defer 会让 retry 预算提前耗尽、调度环中断）。
    func testResumeUnavailableDeferLoopConsumesDeferBudgetNotRetryBudget() {
        let oldKey = UserDefaults.standard.object(forKey: "resumeKeepAliveOnLaunch")
        UserDefaults.standard.set(true, forKey: "resumeKeepAliveOnLaunch")
        defer {
            if let oldKey { UserDefaults.standard.set(oldKey, forKey: "resumeKeepAliveOnLaunch") }
            else { UserDefaults.standard.removeObject(forKey: "resumeKeepAliveOnLaunch") }
        }
        let w = makeWorld(serviceState: .ready)
        w.host.keepAliveMode = .battery
        w.client.probeResult = .unavailable
        let bar = StatusBarController(gate: w.controller)
        bar.attemptResumeStart(remainingRetries: 1, remainingServiceDefers: 2)
        // 真实调度环：两次 1.5s defer 重试 + 预算耗尽 fail-closed；总等待上限给足（≤6s）
        waitUntil(timeout: 6.0) { w.logsMatching("resume-failed reason=service-unavailable").count == 1 }
        XCTAssertEqual(w.logsMatching("resume-deferred reason=service-unavailable").count, 2, "defer 恰好消耗 2 次 defer 预算")
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertTrue(w.fallback.setCalls.isEmpty, "全程不退回密码窗")
        XCTAssertFalse(w.host.keepAliveOn)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: "resumeKeepAliveOnLaunch"), "defer/fail-closed 保留本地键")
    }

    // MARK: - 评审 I-1：重连中 CLI 确认取消 → 重连继续 / 保护恢复

    private func startReconnectWorld() -> GateTestWorld {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        w.client.stateReply = stateReply(desired: true)
        w.client.holdReply = GateReply(ok: true, leaseHeld: true, leaseCount: 1,
                                       gateOn: true, gateOwned: true, desired: true)
        // 模拟 daemon 崩溃：连接失效 + 对账已将闸置 0，尚在重连退避窗内
        w.gateOn = false
        w.client.simulateLeaseLost()
        XCTAssertTrue(w.controller.isApplying, "重连中 applying=true")
        XCTAssertEqual(w.controller.pendingLabel, "apply")
        return w
    }

    func testReconnectStopConfirmCancelKeepsReconnecting() {
        let w = startReconnectWorld()
        w.controller.requestStop(source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1, "重连中 stop 第二拍弹确认窗")
        XCTAssertEqual(w.controller.pendingLabel, "confirm")
        w.presenter.cancel()
        pumpRunLoop()
        // 取消后重连不得被终止：租约/闸恢复、applying 归零
        XCTAssertTrue(waitUntil(timeout: 2.0) {
            w.controller.leaseHeld && w.controller.lastResult == .applied && !w.controller.isApplying
        }, "取消 stop 后重连应恢复租约")
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.host.finishStopCalls, 0, "stop 被取消，保活继续")
        XCTAssertEqual(w.client.holdCalls, ["reconnect"])
        XCTAssertTrue(w.logsMatching("gate-lease-restored").count == 1)
        XCTAssertEqual(w.controller.pendingLabel, "")
    }

    func testReconnectModePluggedConfirmCancelKeepsReconnecting() {
        let w = startReconnectWorld()
        w.controller.requestMode(.plugged, source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        XCTAssertEqual(w.controller.pendingLabel, "confirm")
        w.presenter.cancel()
        pumpRunLoop()
        XCTAssertTrue(waitUntil(timeout: 2.0) {
            w.controller.leaseHeld && w.controller.lastResult == .applied && !w.controller.isApplying
        }, "取消 mode plugged 后重连应恢复租约")
        XCTAssertTrue(w.host.appliedModes.isEmpty, "mode 保持 battery")
        XCTAssertEqual(w.host.keepAliveMode, .battery)
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.host.finishStopCalls, 0)
        XCTAssertTrue(w.logsMatching("gate-lease-restored").count == 1)
    }

    func testReconnectQuitConfirmCancelKeepsReconnecting() {
        let w = startReconnectWorld()
        XCTAssertFalse(w.controller.requestQuit(source: .cli))
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        w.presenter.cancel()
        pumpRunLoop()
        XCTAssertEqual(w.host.terminateCalls, 0, "取消 quit 不退出")
        XCTAssertTrue(waitUntil(timeout: 2.0) {
            w.controller.leaseHeld && w.controller.lastResult == .applied && !w.controller.isApplying
        }, "取消 quit 后重连应恢复租约")
        XCTAssertTrue(w.gateOn)
        XCTAssertEqual(w.host.finishStopCalls, 0)
        XCTAssertTrue(w.logsMatching("gate-lease-restored").count == 1)
    }

    func testReconnectStopConfirmAllowReleasesAndStops() {
        let w = startReconnectWorld()
        w.client.releaseReply = GateReply(ok: true, leaseHeld: false, leaseCount: 0,
                                          gateOn: false, gateOwned: false, desired: false, gateCleared: true)
        w.controller.requestStop(source: .cli)
        pumpRunLoop()
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.client.releaseCalls, ["cli:stop"])
        XCTAssertEqual(w.host.finishStopCalls, 1)
        XCTAssertEqual(w.controller.lastResult, .applied)
        XCTAssertFalse(w.controller.isApplying)
        // 重连已取消：等过第一个退避窗也不应再 hold
        pumpRunLoop(0.5)
        XCTAssertTrue(w.client.holdCalls.isEmpty)
        XCTAssertEqual(w.host.finishStopCalls, 1)
    }

    func testReconnectAllowedStopReleaseFailureRestoresReconnect() {
        let w = startReconnectWorld()
        w.client.releaseReply = nil   // 允许后 release 失败/超时
        w.client.autoCompleteRelease = true
        // 第一次 release（allow 后的 stop release）失败；后续 reconnect rollback 的 release 可以成功
        w.client.releaseReplyQueue = [nil, GateReply(ok: true, leaseHeld: false, leaseCount: 0,
                                                       gateOn: false, gateOwned: false, desired: true, gateCleared: false)]
        w.controller.requestStop(source: .cli)
        pumpRunLoop()
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertEqual(w.host.finishStopCalls, 0, "关闭未发生，保活继续")
        XCTAssertTrue(w.logsMatching("gate-write path=service action=release source=cli result=failed").count == 1)
        // 自动恢复重连：租约/闸重新起来，applying 不卡死（startReconnect 会清 lastResult，成功后为 applied）
        XCTAssertTrue(waitUntil(timeout: 2.5) {
            w.controller.leaseHeld && w.gateOn && !w.controller.isApplying
        }, "允许后 release 失败应恢复重连")
        XCTAssertEqual(w.client.holdCalls, ["reconnect"])
        XCTAssertTrue(w.logsMatching("gate-lease-restored").count == 1)
    }

    // MARK: - 评审 M-1：toggle 真实路径 requestText=toggle（确认窗文案/日志 source）

    func testRealToggleStopPathUsesToggleRequestText() {
        let w = makeWorld(serviceState: .ready, gateOn: true)
        runningBattery(w, leased: true)
        // 首拍（真实入口：request 串 toggle）→ 第二拍消费
        let preview = w.controller.authPreviewReply(for: "toggle")
        XCTAssertNotNil(preview)
        XCTAssertTrue(preview!.contains("确认窗"))
        XCTAssertNil(w.controller.authPreviewReply(for: "toggle"))
        w.controller.requestStop(source: .cli, requestText: "toggle")
        pumpRunLoop()
        let request = w.presenter.pendingRequest
        XCTAssertEqual(request?.requestText, "toggle")
        XCTAssertEqual(request?.intent.command, .stop)
        let copy = GatePolicy.confirmCopy(for: request!.intent)
        XCTAssertEqual(copy.title, "允许关闭合盖不睡眠？")
        XCTAssertTrue(copy.message.contains("ClamAwake toggle"), "确认窗文案显示 toggle，不是 stop")
        w.presenter.cancel()
        pumpRunLoop()
        XCTAssertTrue(w.logsMatching("gate-confirm action=release source=toggle result=cancelled").count == 1)
        XCTAssertTrue(w.logsMatching("gate-confirm action=release source=stop").isEmpty)
    }

    func testRealToggleStartPathUsesToggleRequestText() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.controller.handleEnteredRunning(source: .cli, requestText: "toggle")
        pumpRunLoop()
        let request = w.presenter.pendingRequest
        XCTAssertEqual(request?.requestText, "toggle")
        XCTAssertEqual(request?.intent.command, .start)
        let copy = GatePolicy.confirmCopy(for: request!.intent)
        XCTAssertEqual(copy.title, "允许开启合盖不睡眠？")
        XCTAssertTrue(copy.message.contains("ClamAwake toggle"), "确认窗文案显示 toggle，不是 start")
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertTrue(w.logsMatching("gate-confirm action=hold source=toggle result=allowed").count == 1)
        XCTAssertTrue(w.logsMatching("gate-confirm action=hold source=start").isEmpty)
        XCTAssertEqual(w.client.holdCalls, ["cli:start"])
    }

    func testStatusBarToggleWiringPassesRequestText() throws {
        let fileURL = URL(fileURLWithPath: #filePath)
        let app = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ClamAwake/ClamAwakeApp.swift")
        let text = try String(contentsOf: app, encoding: .utf8)
        XCTAssertTrue(text.contains("gate.requestStop(source: .cli, requestText: \"toggle\")"), "toggle→关 真实路径传 toggle")
        XCTAssertTrue(text.contains("startKeepAlive(source: .cli, requestText: \"toggle\")"), "toggle→开 真实路径传 toggle")
        XCTAssertTrue(text.contains("requestText: self.pendingStartRequestText"), "phase 沿把 requestText 交给 handleEnteredRunning")
    }

    // MARK: - 评审 M-5：确认窗允许后复验 preflight；hold 失败回复也更新 desired

    func testHoldConfirmRevalidationRejectsWhenPreflightFails() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        w.controller.handleEnteredRunning(source: .cli)
        pumpRunLoop()
        XCTAssertEqual(w.presenter.requests.count, 1)
        w.host.preflightOK = false   // 确认窗期间电量/热压力越线
        w.presenter.allow()
        pumpRunLoop()
        XCTAssertTrue(w.client.holdCalls.isEmpty, "复验 preflight 不过不得发 hold")
        XCTAssertEqual(w.controller.lastResult, .cancelled)
        XCTAssertEqual(w.host.finishStopCalls, 1, "开启回滚")
        XCTAssertFalse(w.gateOn)
        XCTAssertTrue(w.logsMatching("gate-write path=service action=hold source=cli result=cancelled").count == 1)
    }

    func testHoldFailureReplyUpdatesDaemonDesired() {
        let w = makeWorld(serviceState: .ready)
        runningBattery(w)
        // 先建立 daemonDesired=false 的已知值
        w.client.stateReply = stateReply(desired: false)
        w.controller.refreshStatus()
        XCTAssertEqual(w.controller.daemonDesired, false)
        // hold 失败回复仍带 daemon 当前 desired=true（例如写闸失败但 desired 已落盘/回滚后值）——必须更新 daemonDesired
        w.client.holdReply = GateReply(ok: false, errorCode: "gate_write_failed", message: "pmset failed",
                                       leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: true)
        w.controller.handleEnteredRunning(source: .menu)
        pumpRunLoop()
        XCTAssertEqual(w.controller.serviceState, .unavailable)
        XCTAssertEqual(w.controller.lastResult, .failed)
        XCTAssertEqual(w.controller.daemonDesired, true, "失败回复里的 desired 必须写入 daemonDesired（M-5）")
        XCTAssertEqual(w.host.finishStopCalls, 1)
    }
}
