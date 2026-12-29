import XCTest
@testable import ClamAwake

/// 纯策略表（§5.2 / §5.4 / §4.2 / §4.3 / §9.3）：无 I/O、无 XPC、不碰真实 pmset。
final class GatePolicyTests: XCTestCase {
    override func setUp() {
        super.setUp()
        ControlAuth.consume()
    }

    override func tearDown() {
        ControlAuth.consume()
        super.tearDown()
    }

    private func snap(
        mode: KeepAliveMode = .battery,
        keepAliveOn: Bool = false,
        protecting: Bool = false,
        actualGate: Bool = false,
        leaseHeld: Bool = false,
        serviceState: GateServiceState = .ready,
        applying: Bool = false,
        confirming: Bool = false,
        preflightOK: Bool = true
    ) -> GateSnapshot {
        GateSnapshot(mode: mode, keepAliveOn: keepAliveOn, protecting: protecting,
                     actualGate: actualGate, leaseHeld: leaseHeld, serviceState: serviceState,
                     applying: applying, confirming: confirming, preflightOK: preflightOK)
    }

    // MARK: - 非闸命令

    func testNonGateCommandsNeverNeedConfirm() {
        for request in ["status", "login on", "login off", "battery-stop on", "thermal-stop off",
                        "countdown 15", "readme", "help", "unknown"] {
            XCTAssertNil(GateCommand(request: request), "\(request) 不应是闸命令")
        }
        XCTAssertEqual(GateCommand.allCases.count, 6)
        XCTAssertEqual(Set(GateCommand.allCases.map(\.rawValue)),
                       ["start", "stop", "toggle", "mode battery", "mode plugged", "quit"])
        // 服务 ready 且一切闸条件都满足时，非闸命令仍无需确认（不存在对应 GateCommand）
        let s = snap(mode: .battery, keepAliveOn: true, protecting: true, leaseHeld: true)
        XCTAssertFalse(GatePolicy.needsTwoPit(for: .stop, snapshot: snap(mode: .plugged, keepAliveOn: true, actualGate: false, leaseHeld: false)))
        XCTAssertNotNil(GatePolicy.intent(for: .stop, snapshot: s))
    }

    // MARK: - 5.2 判定表：start / stop / toggle / mode / quit × 服务/回退 × 状态

    func testStartIntentAcrossMatrix() {
        for mode in [KeepAliveMode.battery, .plugged] {
            for service in GateServiceState.allCases {
                for keepAliveOn in [false, true] {
                    for actualGate in [false, true] {
                        for leaseHeld in [false, true] {
                            for preflightOK in [false, true] {
                                let s = snap(mode: mode, keepAliveOn: keepAliveOn, protecting: keepAliveOn,
                                             actualGate: actualGate, leaseHeld: leaseHeld,
                                             serviceState: service, preflightOK: preflightOK)
                                let satisfied = service == .ready ? leaseHeld : actualGate
                                let expected = mode == .battery && !keepAliveOn && preflightOK && !satisfied
                                let intent = GatePolicy.intent(for: .start, snapshot: s)
                                XCTAssertEqual(intent != nil, expected,
                                               "mode=\(mode) service=\(service) on=\(keepAliveOn) gate=\(actualGate) lease=\(leaseHeld) preflight=\(preflightOK)")
                                if let intent {
                                    XCTAssertEqual(intent.kind, .hold)
                                    XCTAssertEqual(intent.command, .start)
                                    XCTAssertEqual(intent.reason, "start")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func testStopIntentAcrossMatrix() {
        for service in GateServiceState.allCases {
            for actualGate in [false, true] {
                for leaseHeld in [false, true] {
                    for applying in [false, true] {
                        for confirming in [false, true] {
                            let s = snap(actualGate: actualGate, leaseHeld: leaseHeld,
                                         serviceState: service, applying: applying, confirming: confirming)
                            let expected = service == .ready
                                ? (leaseHeld || actualGate || applying || confirming)
                                : (actualGate || applying)
                            let intent = GatePolicy.intent(for: .stop, snapshot: s)
                            XCTAssertEqual(intent != nil, expected)
                            if let intent {
                                XCTAssertEqual(intent.kind, .release)
                                XCTAssertEqual(intent.command, .stop)
                            }
                        }
                    }
                }
            }
        }
    }

    func testToggleResolvesByStateAndPath() {
        // 未保活 → 按 start 首拍；已保活 → 按 stop 首拍
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: false))?.kind, .hold)
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: false))?.requestText, "toggle")
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: false))?.command, .start)
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: true, leaseHeld: true))?.kind, .release)
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: true, leaseHeld: true))?.requestText, "toggle")
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: true, leaseHeld: true))?.command, .stop)
        // 运行中但无闸可撤 → 无需确认
        XCTAssertNil(GatePolicy.intent(for: .toggle, snapshot: snap(mode: .plugged, keepAliveOn: true, actualGate: false, leaseHeld: false)))
        // 飞行中状态变化：确认期间（confirming）toggle 视为需撤闸
        XCTAssertEqual(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: true, confirming: true))?.kind, .release)
        // 启动中（starting 计入 keepAliveOn）但无闸可撤 → 不进两拍，直接 stop
        XCTAssertNil(GatePolicy.intent(for: .toggle, snapshot: snap(keepAliveOn: true, protecting: false)))
    }

    func testModeIntent() {
        // mode battery：保护中且需补闸/接管（服务看 leaseHeld，回退看 actualGate）；预检过
        XCTAssertEqual(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true))?.kind, .hold)
        XCTAssertEqual(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true))?.command, .modeBattery)
        XCTAssertNil(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true, leaseHeld: true)))
        XCTAssertNil(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: false)))
        XCTAssertNil(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true, preflightOK: false)))
        XCTAssertEqual(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true, actualGate: false, serviceState: .notInstalled))?.kind, .hold)
        XCTAssertNil(GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true, actualGate: true, serviceState: .notInstalled)))
        // mode plugged：needRelease；无闸可撤 → nil（控制器另发 release-sweep 清 desired）
        XCTAssertEqual(GatePolicy.intent(for: .modePlugged, snapshot: snap(keepAliveOn: true, leaseHeld: true))?.kind, .release)
        XCTAssertNil(GatePolicy.intent(for: .modePlugged, snapshot: snap(mode: .plugged, keepAliveOn: true, actualGate: false, leaseHeld: false)))
        XCTAssertEqual(GatePolicy.intent(for: .modePlugged, snapshot: snap(keepAliveOn: false, actualGate: true))?.kind, .release)
        XCTAssertEqual(GatePolicy.intent(for: .modePlugged, snapshot: snap(keepAliveOn: true, applying: true))?.kind, .release)
    }

    func testQuitIntent() {
        // 服务模式：leaseHeld/actualGate/applying/confirming 任一即需确认
        XCTAssertEqual(GatePolicy.intent(for: .quit, snapshot: snap(keepAliveOn: true, leaseHeld: true))?.kind, .release)
        XCTAssertEqual(GatePolicy.intent(for: .quit, snapshot: snap(keepAliveOn: true, leaseHeld: true))?.reason, "quit")
        XCTAssertNil(GatePolicy.intent(for: .quit, snapshot: snap(mode: .plugged, keepAliveOn: true, leaseHeld: false)))
        // 回退模式：闸 on / applying 才需确认
        XCTAssertEqual(GatePolicy.intent(for: .quit, snapshot: snap(actualGate: true, serviceState: .notInstalled))?.kind, .release)
        XCTAssertNil(GatePolicy.intent(for: .quit, snapshot: snap(actualGate: false, serviceState: .unavailable)))
        // 非 ready 状态下 leaseHeld 不参与回退判定
        XCTAssertNil(GatePolicy.intent(for: .quit, snapshot: snap(actualGate: false, leaseHeld: true, serviceState: .mismatch)))
    }

    func testPullGuardIntentForEnteringRunning() {
        XCTAssertEqual(GatePolicy.pullGuardIntent(snapshot: snap(keepAliveOn: true, protecting: true))?.kind, .hold)
        XCTAssertNil(GatePolicy.pullGuardIntent(snapshot: snap(keepAliveOn: true, protecting: true, leaseHeld: true)))
        XCTAssertNil(GatePolicy.pullGuardIntent(snapshot: snap(mode: .plugged, keepAliveOn: true, protecting: true)))
        // start 已过预检；进入 running 补闸不受此刻 preflightOK 影响
        XCTAssertEqual(GatePolicy.pullGuardIntent(snapshot: snap(keepAliveOn: true, protecting: true, preflightOK: false))?.kind, .hold)
    }

    // MARK: - 5.4 prompt_text 与 4.3 确认窗文案

    func testPromptTextServiceConfirmWindowWording() {
        let open = GatePolicy.intent(for: .start, snapshot: snap())!
        let openPrompt = GatePolicy.promptText(intent: open, path: .service, command: .start)
        XCTAssertTrue(openPrompt.contains("即将弹出确认窗"))
        XCTAssertTrue(openPrompt.contains("无需输入管理员密码"))
        XCTAssertTrue(openPrompt.contains("开启合盖不睡眠"))
        for command in [GateCommand.stop, .modePlugged, .quit] {
            let s = snap(keepAliveOn: true, leaseHeld: true)
            let intent = GatePolicy.intent(for: command, snapshot: s)!
            let prompt = GatePolicy.promptText(intent: intent, path: .service, command: command)
            XCTAssertTrue(prompt.contains("即将弹出确认窗"), "\(command)")
            XCTAssertTrue(prompt.contains("无需输入管理员密码"), "\(command)")
            XCTAssertTrue(prompt.contains("请点击『允许』"), "\(command)")
        }
        let pluggedPrompt = GatePolicy.promptText(intent: GatePolicy.intent(for: .modePlugged, snapshot: snap(leaseHeld: true))!, path: .service, command: .modePlugged)
        XCTAssertTrue(pluggedPrompt.contains("切换到只在充电时不睡"))
        let quitPrompt = GatePolicy.promptText(intent: GatePolicy.intent(for: .quit, snapshot: snap(leaseHeld: true))!, path: .service, command: .quit)
        XCTAssertTrue(quitPrompt.contains("退出 ClamAwake"))
        let modeBatteryPrompt = GatePolicy.promptText(intent: GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true))!, path: .service, command: .modeBattery)
        XCTAssertTrue(modeBatteryPrompt.contains("开启合盖不睡眠"))
    }

    func testPromptTextFallbackKeepsLegacyWording() {
        let fallbackStart = GatePolicy.intent(for: .start, snapshot: snap(serviceState: .notInstalled))!
        XCTAssertEqual(GatePolicy.promptText(intent: fallbackStart, path: .fallback, command: .start),
                       "即将弹出管理员授权窗：请先告知用户「输密码以允许合盖不睡眠」，用户准备好后重新执行本命令")
        let fallbackStop = GatePolicy.intent(for: .stop, snapshot: snap(actualGate: true, serviceState: .unavailable))!
        XCTAssertEqual(GatePolicy.promptText(intent: fallbackStop, path: .fallback, command: .stop),
                       "即将弹出管理员授权窗：请先告知用户「输密码以恢复系统默认睡眠」，用户准备好后重新执行本命令")
        let fallbackPlugged = GatePolicy.intent(for: .modePlugged, snapshot: snap(actualGate: true, serviceState: .mismatch))!
        XCTAssertTrue(GatePolicy.promptText(intent: fallbackPlugged, path: .fallback, command: .modePlugged).contains("输密码以切换到只在充电时不睡"))
        let fallbackQuit = GatePolicy.intent(for: .quit, snapshot: snap(actualGate: true, serviceState: .mismatch))!
        XCTAssertTrue(GatePolicy.promptText(intent: fallbackQuit, path: .fallback, command: .quit).contains("输密码以退出 ClamAwake（会先撤除系统级禁睡）"))
        let fallbackBattery = GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true, serviceState: .notInstalled))!
        XCTAssertTrue(GatePolicy.promptText(intent: fallbackBattery, path: .fallback, command: .modeBattery).contains("输密码以切换到任何情况都不睡"))
    }

    func testConfirmCopy() {
        let holdStart = GatePolicy.intent(for: .start, snapshot: snap())!
        XCTAssertEqual(GatePolicy.confirmTitle(for: holdStart), "允许开启合盖不睡眠？")
        XCTAssertTrue(GatePolicy.confirmBody(for: holdStart).contains("pmset disablesleep=1"))
        let holdMode = GatePolicy.intent(for: .modeBattery, snapshot: snap(mode: .plugged, keepAliveOn: true))!
        XCTAssertEqual(GatePolicy.confirmTitle(for: holdMode), "允许切换到『任何情况都不睡』？")
        let releaseStop = GatePolicy.intent(for: .stop, snapshot: snap(keepAliveOn: true, leaseHeld: true))!
        XCTAssertEqual(GatePolicy.confirmTitle(for: releaseStop), "允许关闭合盖不睡眠？")
        XCTAssertTrue(GatePolicy.confirmBody(for: releaseStop).contains("撤除系统级禁睡并恢复默认睡眠"))
        let releaseMode = GatePolicy.intent(for: .modePlugged, snapshot: snap(keepAliveOn: true, leaseHeld: true))!
        XCTAssertEqual(GatePolicy.confirmTitle(for: releaseMode), "允许切换到『只在充电时不睡』？")
        XCTAssertTrue(GatePolicy.confirmBody(for: releaseMode).contains("保活继续但电池上合盖会睡"))
        let releaseQuit = GatePolicy.intent(for: .quit, snapshot: snap(keepAliveOn: true, leaseHeld: true))!
        XCTAssertEqual(GatePolicy.confirmTitle(for: releaseQuit), "允许退出 ClamAwake？")
        let copy = GatePolicy.confirmCopy(for: releaseQuit)
        XCTAssertTrue(copy.message.contains("由命令行/智能体发起：ClamAwake quit"))
        XCTAssertTrue(copy.message.contains("点击允许即可，无需输入管理员密码"))
        XCTAssertTrue(copy.message.contains("120 秒未选择视为取消"))
        // toggle 保留原始命令串（日志/文案）
        let toggleQuitIntent = GateIntent(kind: .release, command: .quit, reason: "quit", requestText: "toggle", source: .cli)
        XCTAssertTrue(GatePolicy.confirmCopy(for: toggleQuitIntent).message.contains("ClamAwake toggle"))
    }

    // MARK: - 取消 / 超时 / 失败终态映射

    func testTerminalActionMapping() {
        for result in [GateOperationResult.applied, .cancelled, .timeout, .failed] {
            XCTAssertEqual(GatePolicy.terminalAction(for: .start, path: .service, result: result),
                           result == .applied ? .applied : .rollback)
            XCTAssertEqual(GatePolicy.terminalAction(for: .stop, path: .service, result: result),
                           result == .applied ? .applied : .noOp)
            XCTAssertEqual(GatePolicy.terminalAction(for: .modeBattery, path: .service, result: result),
                           result == .applied ? .applied : .modeUnchanged)
            XCTAssertEqual(GatePolicy.terminalAction(for: .modePlugged, path: .service, result: result),
                           result == .applied ? .applied : .modeUnchanged)
            XCTAssertEqual(GatePolicy.terminalAction(for: .quit, path: .service, result: result),
                           result == .applied ? .applied : (result == .failed ? .quitAnyway : .quitCancelled))
            XCTAssertEqual(GatePolicy.terminalAction(for: .quit, path: .fallback, result: result),
                           result == .applied ? .applied : .quitAnyway)
        }
        // 回退路径取消 quit 仍退出（0.3.11 行为）；开启取消回滚；关闭取消 no-op
        XCTAssertEqual(GatePolicy.terminalAction(for: .quit, path: .fallback, result: .cancelled), .quitAnyway)
        XCTAssertEqual(GatePolicy.terminalAction(for: .start, path: .fallback, result: .timeout), .rollback)
        XCTAssertEqual(GatePolicy.terminalAction(for: .stop, path: .fallback, result: .cancelled), .noOp)
    }

    func testConfirmResultTerminalMapping() {
        XCTAssertEqual(GateConfirmResult.allowed.terminalResult, .applied)
        XCTAssertEqual(GateConfirmResult.cancelled.terminalResult, .cancelled)
        XCTAssertEqual(GateConfirmResult.replaced.terminalResult, .cancelled)
        XCTAssertEqual(GateConfirmResult.timeout.terminalResult, .timeout)
        XCTAssertTrue(GateConfirmResult.allowed.isAllowed)
        XCTAssertFalse(GateConfirmResult.replaced.isAllowed)
    }

    // MARK: - 4.2 启动恢复判定

    func testResumeDecisionMatrix() {
        for local in [false, true] {
            for state in GateServiceState.allCases {
                for desired in [Optional<Bool>.some(true), .some(false), .none] {
                    for mode in [KeepAliveMode.battery, .plugged] {
                        for preflightOK in [false, true] {
                            let decision = GatePolicy.resumeDecision(
                                localResumeKey: local, serviceState: state, desired: desired,
                                keepAliveMode: mode, preflightOK: preflightOK)
                            let expected: GateResumeDecision
                            if !local {
                                expected = .noOp
                            } else if state == .unavailable {
                                expected = .deferServiceUnavailable  // 0.4.1：暂态冷启动 defer 重试
                            } else if state != .ready {
                                expected = .fallback
                            } else if desired == nil {
                                expected = .defer
                            } else if mode == .plugged {
                                expected = .allowPlugged
                            } else if desired == true {
                                expected = preflightOK ? .allowBattery : .defer
                            } else {
                                expected = .denyClear
                            }
                            XCTAssertEqual(decision, expected,
                                           "local=\(local) state=\(state) desired=\(String(describing: desired)) mode=\(mode) preflight=\(preflightOK)")
                        }
                    }
                }
            }
        }
        // 伪造 resume 不产生 hold：desired=false 且 battery → denyClear
        XCTAssertEqual(GatePolicy.resumeDecision(localResumeKey: true, serviceState: .ready, desired: false, keepAliveMode: .battery, preflightOK: true), .denyClear)
        // 非 ready 沿用 0.3.11（本地键）
        // 0.4.1（goal-0c75e0）：unavailable=暂态冷启动 → defer 重试，不回退密码窗
        XCTAssertEqual(GatePolicy.resumeDecision(localResumeKey: true, serviceState: .unavailable, desired: nil, keepAliveMode: .battery, preflightOK: true), .deferServiceUnavailable)
        XCTAssertEqual(GatePolicy.resumeDecision(localResumeKey: true, serviceState: .unavailable, desired: nil, keepAliveMode: .plugged, preflightOK: true), .deferServiceUnavailable)
        // not_installed / mismatch 仍是持久回退
        XCTAssertEqual(GatePolicy.resumeDecision(localResumeKey: true, serviceState: .notInstalled, desired: nil, keepAliveMode: .battery, preflightOK: true), .fallback)
        XCTAssertEqual(GatePolicy.resumeDecision(localResumeKey: true, serviceState: .mismatch, desired: nil, keepAliveMode: .battery, preflightOK: true), .fallback)
        // desired 未知 fail-closed
        XCTAssertEqual(GatePolicy.resumeDecision(localResumeKey: true, serviceState: .ready, desired: nil, keepAliveMode: .plugged, preflightOK: true), .defer)
    }

    func testReconnectOnlyWhenDaemonDesiredTrue() {
        XCTAssertTrue(GatePolicy.shouldReconnectHold(desired: true))
        XCTAssertFalse(GatePolicy.shouldReconnectHold(desired: false))
        XCTAssertFalse(GatePolicy.shouldReconnectHold(desired: nil))
    }

    func testPathSelection() {
        XCTAssertEqual(GatePolicy.path(for: .ready), .service)
        XCTAssertEqual(GatePolicy.path(for: .notInstalled), .fallback)
        XCTAssertEqual(GatePolicy.path(for: .unavailable), .fallback)
        XCTAssertEqual(GatePolicy.path(for: .mismatch), .fallback)
    }

    // MARK: - ControlAuth（300s / 精确 action / 消费 / 过期）

    func testControlAuthWindowExactActionAndConsume() {
        let defaults = UserDefaults.standard
        XCTAssertFalse(ControlAuth.announced(for: "start"))
        XCTAssertEqual(ControlAuth.window, 300)

        ControlAuth.announce(for: "start")
        XCTAssertTrue(ControlAuth.announced(for: "start"))
        XCTAssertFalse(ControlAuth.announced(for: "stop"), "预告必须精确匹配命令")
        XCTAssertFalse(ControlAuth.announced(for: "mode battery"))
        // 未消费前重复判定仍为真（多个进程读同一标记）
        XCTAssertTrue(ControlAuth.announced(for: "start"))
        ControlAuth.consume()
        XCTAssertFalse(ControlAuth.announced(for: "start"))
        XCTAssertNil(defaults.object(forKey: ControlAuth.announcedAtKey))
        XCTAssertNil(defaults.object(forKey: ControlAuth.announcedActionKey))

        // 评审 M-2：无 action 记录不再通配——缺 action 必须视为未预告（手写时间戳不能跳过转达）
        defaults.set(Int(Date().timeIntervalSince1970), forKey: ControlAuth.announcedAtKey)
        defaults.removeObject(forKey: ControlAuth.announcedActionKey)
        XCTAssertFalse(ControlAuth.announced(for: "whatever"))
        XCTAssertFalse(ControlAuth.announced(for: "start"))
        // 过期（>300s）与未来时间戳均无效（带合法 action 也一样）
        defaults.set(Int(Date().timeIntervalSince1970) - 301, forKey: ControlAuth.announcedAtKey)
        defaults.set("whatever", forKey: ControlAuth.announcedActionKey)
        XCTAssertFalse(ControlAuth.announced(for: "whatever"))
        defaults.set(Int(Date().timeIntervalSince1970) + 30, forKey: ControlAuth.announcedAtKey)
        XCTAssertFalse(ControlAuth.announced(for: "whatever"))
        // 窗口内（299s）有效，且 action 仍须精确
        defaults.set(Int(Date().timeIntervalSince1970) - 299, forKey: ControlAuth.announcedAtKey)
        defaults.set("mode plugged", forKey: ControlAuth.announcedActionKey)
        XCTAssertTrue(ControlAuth.announced(for: "mode plugged"))
        XCTAssertFalse(ControlAuth.announced(for: "mode battery"))
        ControlAuth.consume()
    }

    func testControlAuthPreviewFormat() {
        let preview = ControlAuth.preview(prompt: "即将弹出确认窗")
        XCTAssertTrue(preview.hasPrefix(ControlAuth.needsUserAuthPrefix))
        XCTAssertTrue(preview.contains("prompt_text=即将弹出确认窗"))
    }
}
