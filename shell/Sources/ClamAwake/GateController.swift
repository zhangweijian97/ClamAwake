// ClamAwake 开关免密 B — 掌闸控制器（App 侧唯一闸控制面）
// GPL-3.0，见仓库 LICENSE
//
// 统一接管 SleepGuard 写入调用：入口探测/回退唯一判定、服务模式确认窗（仅 CLI）与回退 osascript、
// CLI 两拍首拍文案、启动恢复门（daemon desired）、租约失联重连（须 desired=true）/回滚、
// 维护窗口与 in-app 安装/修复/卸载、自动停止/引擎收尾/quit 收尾服务模式自动 release、
// status 新字段与 shell.log 事件。设计依据：实施单 §4.1–§4.6、§5.2、§6.5。

import Foundation
import ClamAwakeGateCore

// MARK: - 宿主与回退执行器抽象

protocol GateControllerHost: AnyObject {
    var keepAliveMode: KeepAliveMode { get }
    var keepAliveOn: Bool { get }
    var isProtecting: Bool { get }
    var preflightOK: Bool { get }
    func applyGateMode(_ mode: KeepAliveMode)
    func finishStopForGate()
    func terminateForGate()
    func postGateNotification(title: String, body: String)
}

/// SleepGuardManager 作为回退执行器的抽象（osascript + 取消识别 + 假闸/实际读数）。
protocol FallbackGateExecuting: AnyObject {
    var isEnabled: Bool { get }
    var isApplying: Bool { get }
    var lastError: String? { get }
    func refresh()
    func setEnabled(_ on: Bool, whenDone: (() -> Void)?)
}

typealias GateAdminRunner = (String, @escaping (Int32, String) -> Void) -> Void

// MARK: - 控制器

final class GateController {
    private let host: GateControllerHost
    private let client: GateServicing
    private let presenter: ConfirmationPresenting
    private let fallback: FallbackGateExecuting
    private let reader: () -> Bool
    private let log: (String) -> Void
    private let adminRunner: GateAdminRunner
    private let uninstallPrompt: () -> Bool

    // MARK: 对外状态（§4.1）

    private(set) var serviceState: GateServiceState = .notInstalled
    private(set) var leaseHeld: Bool = false
    private(set) var actualGate: Bool = false
    private(set) var lastResult: GateOperationResult?
    private(set) var lastError: String?
    private(set) var daemonDesired: Bool?
    /// 服务 RPC / 落闸 / 租约重连 / 回退写入在途
    private(set) var applying: Bool = false
    /// 维护窗口（in-app 安装/修复/卸载进行中；抑制租约失联回滚）
    private(set) var maintenance: Bool = false

    private var activeConfirm: GateConfirmRequest?
    private var confirmationContinuation: ((GateOperationResult) -> Void)?
    /// mode 切换触发取消 pending hold 确认时，抑制该 hold 的回滚（沿用保护）
    private var suppressPendingHoldRollback = false
    private var suppressTerminationRelease = false

    // 租约失联重连
    private var reconnectGeneration = 0
    private var reconnectActive = false
    private let reconnectDelays: [TimeInterval] = [0.25, 0.5, 0.75, 1.0, 1.5]
    /// 最近一次 evaluateResume 签发的许可票据（评审 C-2）；handleEnteredRunning(.resume) 消费一次后清空。
    private(set) var resumeTicket: GateResumeTicket?

    init(
        host: GateControllerHost,
        client: GateServicing = GateServiceClient(),
        presenter: ConfirmationPresenting = GateConfirmDialog(),
        fallback: FallbackGateExecuting = SleepGuardManager(),
        actualGateReader: (() -> Bool)? = nil,
        logger: @escaping (String) -> Void = { ShellEventLog.append($0) },
        adminRunner: @escaping GateAdminRunner = GateController.runAdminScript,
        uninstallPrompt: @escaping () -> Bool = GateConfirmDialog.confirmUninstallAlert
    ) {
        self.host = host
        self.client = client
        self.presenter = presenter
        self.fallback = fallback
        self.reader = actualGateReader ?? { SleepGuardManager.readSleepDisabled() }
        self.log = logger
        self.adminRunner = adminRunner
        self.uninstallPrompt = uninstallPrompt
        self.actualGate = self.reader()
        client.onLeaseLost = { [weak self] in self?.handleLeaseLost() }
    }

    // MARK: - 读数与状态字段

    var isConfirming: Bool { activeConfirm != nil }
    var currentConfirmRequest: GateConfirmRequest? { activeConfirm }

    /// gate_pending：confirm / apply / 空
    var pendingLabel: String {
        if activeConfirm != nil { return "confirm" }
        if applying || fallback.isApplying { return "apply" }
        return ""
    }

    /// 兼容旧调用面：isApplying = applying 或 confirming 非空
    var isApplying: Bool { applying || fallback.isApplying || activeConfirm != nil }
    var isEnabled: Bool { actualGate }

    /// gate_desired：ready 且读到时 yes/no；否则 unknown。
    var desiredLabel: String {
        guard serviceState == .ready, let daemonDesired else { return "unknown" }
        return daemonDesired ? "yes" : "no"
    }

    var pendingStateLabel: String { pendingLabel }
    var lastResultLabel: String { lastResult?.rawValue ?? "" }

    /// 供宿主写入同一 shell.log / 测试 logger 的事件（resume-* 等）。
    func logEvent(_ message: String) { log(message) }

    func refreshActualGate() {
        actualGate = reader()
        leaseHeld = client.leaseHeld
    }

    /// 操作入口探测（唯一回退点判据）。
    @discardableResult
    func refreshProbe() -> GateServiceState {
        let state = client.probe()
        updateServiceState(state)
        leaseHeld = client.leaseHeld
        actualGate = reader()
        return state
    }

    /// status 用：现探测 + ready 时现读 state.desired；不改 lastResult。
    func refreshStatus() {
        let state = client.probe()
        updateServiceState(state)
        actualGate = reader()
        leaseHeld = client.leaseHeld
        if state == .ready {
            if let reply = client.readState() {
                setDaemonDesired(reply.desired)
            } else {
                setDaemonDesired(nil)
            }
        } else {
            setDaemonDesired(nil)
        }
    }

    private func updateServiceState(_ state: GateServiceState) {
        if state != serviceState {
            serviceState = state
            log("gate-service state=\(state.rawValue)")
        }
        if state != .ready {
            daemonDesired = nil
        }
    }

    private func setDaemonDesired(_ value: Bool?) {
        if value != daemonDesired, let value {
            log("gate-desired value=\(value ? "true" : "false")")
        }
        daemonDesired = value
    }

    func makeSnapshot(serviceState: GateServiceState? = nil, preflightOK: Bool? = nil) -> GateSnapshot {
        GateSnapshot(
            mode: host.keepAliveMode,
            keepAliveOn: host.keepAliveOn,
            protecting: host.isProtecting,
            actualGate: actualGate,
            leaseHeld: leaseHeld,
            serviceState: serviceState ?? self.serviceState,
            applying: applying || fallback.isApplying,
            confirming: activeConfirm != nil,
            preflightOK: preflightOK ?? host.preflightOK
        )
    }

    // MARK: - 两拍首拍（CLI）

    /// 返回非 nil = 第一拍预告（exit 5）；nil = 放行（第二拍已消费，或无需确认）。
    func authPreviewReply(for request: String) -> String? {
        guard let command = GateCommand(request: request) else { return nil }
        let state = refreshProbe()
        let snapshot = makeSnapshot(serviceState: state)
        guard let intent = GatePolicy.intent(for: command, snapshot: snapshot) else {
            if ControlAuth.announced(for: request) { ControlAuth.consume() }
            return nil
        }
        if ControlAuth.announced(for: request) {
            ControlAuth.consume()
            return nil
        }
        ControlAuth.announce(for: request)
        let path = GatePolicy.path(for: state)
        return ControlAuth.preview(prompt: GatePolicy.promptText(intent: intent, path: path, command: command))
    }

    // MARK: - 启停（进入 running 补闸 / 停止撤闸）

    /// 新一次开启请求开始（由 StatusBar 在 startKeepAlive 起点调用）：清上一次终态。
    func noteStartRequested() {
        lastResult = nil
        lastError = nil
    }

    /// 进入 running 后补闸/接管：服务模式（CLI 来源先确认窗）/回退 osascript；失败/取消回滚开启。
    /// `requestText`：CLI 原始请求串（toggle 时保留 toggle 用于确认窗与 gate-confirm 日志 source）。
    func handleEnteredRunning(source: GateSource, requestText: String? = nil) {
        guard !maintenance else { return }
        // 非 .resume 的新一次开启不消费启动恢复票据（防旧票据被后续误用）
        if source != .resume { resumeTicket = nil }
        let state = refreshProbe()
        actualGate = reader()
        let snapshot = makeSnapshot(serviceState: state, preflightOK: true)
        guard var intent = GatePolicy.pullGuardIntent(snapshot: snapshot) else {
            if source == .resume { resumeTicket = nil }
            return
        }
        let path = GatePolicy.path(for: state)
        lastResult = nil
        lastError = nil
        intent.source = source
        if let requestText { intent.requestText = requestText }
        if source == .resume {
            let ticket = resumeTicket
            resumeTicket = nil
            handleResumeEnteredRunning(intent: intent, ticket: ticket, path: path)
            return
        }
        switch path {
        case .service:
            if source == .cli {
                presentHoldConfirmation(intent: intent) { [weak self] result in
                    self?.handleStartHoldResult(result)
                }
            } else {
                applyHoldViaService(source: source, command: intent.command, reason: intent.reason) { [weak self] result in
                    self?.handleStartHoldResult(result)
                }
            }
        case .fallback:
            applyHoldViaFallback(source: source, command: intent.command) { [weak self] result in
                self?.handleStartHoldResult(result)
            }
        }
    }

    /// 评审 C-2：启动恢复（.resume）在真正 hold 前的授权门。
    /// 票据必须与评估时的 mode/路径一致；服务路径只接受「ready + allowBattery + battery + desired=true」，
    /// 且 applyHoldViaService 内还会现读一次 daemon state.desired；fallback→ready 仍走回退 osascript
    /// （管理员密码窗），绝不转成服务路径无确认 hold；其余不匹配一律不 hold 并回滚。
    private func handleResumeEnteredRunning(intent: GateIntent, ticket: GateResumeTicket?, path: GatePath) {
        let onResult: (GateOperationResult) -> Void = { [weak self] result in
            self?.handleStartHoldResult(result)
        }
        // 评估时是回退票据（battery）：无论此刻 probe 是否已变 ready，都只走回退 osascript 路径（密码窗）
        if let ticket, ticket.authorizesFallbackBatteryHold, host.keepAliveMode == .battery {
            applyHoldViaFallback(source: .resume, command: .start, completion: onResult)
            return
        }
        if path == .service, let ticket, ticket.authorizesServiceBatteryHold, host.keepAliveMode == .battery {
            // applyHoldViaService(source: .resume) 内会现读 state.desired，非 true 即拒绝（不 hold、回滚）
            applyHoldViaService(source: .resume, command: .start, reason: "start", completion: onResult)
            return
        }
        // 票据缺失 / allowPlugged 后改 battery / allowBattery 但路径变回退 / 模式不符 → fail-closed
        denyResumeHold(ticket: ticket)
    }

    private func denyResumeHold(ticket: GateResumeTicket?) {
        let reason: String
        if let ticket {
            if ticket.desired == false {
                reason = "desired-false"
            } else if ticket.mode != host.keepAliveMode {
                reason = "mode-changed"
            } else if ticket.serviceState != .ready {
                reason = "service-changed"
            } else {
                reason = "ticket-mismatch"
            }
        } else {
            reason = "no-ticket"
        }
        log("resume-denied reason=\(reason)")
        lastResult = .failed
        lastError = nil
        if host.keepAliveMode == .battery, host.keepAliveOn {
            // 回滚开启：停引擎并清本地 resume 键（fail-closed，不 hold、不弹密码窗）
            host.finishStopForGate()
        }
    }

    private func handleStartHoldResult(_ result: GateOperationResult) {
        switch result {
        case .applied:
            break
        case .cancelled, .timeout, .failed:
            if suppressPendingHoldRollback { return }
            // 若在途期间已切到 plugged 则不回滚（沿用现有保护）
            if host.keepAliveMode == .battery {
                host.finishStopForGate()
            }
        }
    }

    /// 手动停止（菜单/右键/CLI）：需要撤闸时走对应路径与确认；无闸可撤直接停（服务模式仍清 desired）。
    /// `requestText`：CLI 原始请求串（toggle 时保留 toggle 用于确认窗与 gate-confirm source）。
    func requestStop(source: GateSource, requestText: String? = nil) {
        // 评审 I-1：CLI 来源不在此取消重连——确认窗取消/超时后重连继续（恢复租约）；
        // 只有允许后（beforeApply）或菜单等直接执行来源才取消重连；applying 由重连状态一致维护。
        if source != .cli { cancelReconnect() }
        cancelActiveConfirmation()
        lastResult = nil
        lastError = nil
        let state = refreshProbe()
        actualGate = reader()
        let path = GatePolicy.path(for: state)
        let snapshot = makeSnapshot(serviceState: state)
        guard var intent = GatePolicy.intent(for: .stop, snapshot: snapshot) else {
            if path == .service {
                fireReleaseSweep(source: source, reason: "stop")
            }
            host.finishStopForGate()
            return
        }
        intent.source = source
        if let requestText { intent.requestText = requestText }
        switch path {
        case .service:
            if source == .cli {
                presentReleaseConfirmation(intent: intent, beforeApply: { [weak self] in
                    self?.cancelReconnect()
                }) { [weak self] result in
                    guard let self else { return }
                    switch result {
                    case .applied:
                        self.host.finishStopForGate()
                    case .failed:
                        self.restoreReconnectIfNeeded()
                    case .cancelled, .timeout:
                        break // 重连若在途保持继续；保护继续
                    }
                }
            } else {
                applyReleaseViaService(source: source, command: .stop, reason: "stop") { [weak self] result in
                    if result == .applied { self?.host.finishStopForGate() }
                    else { self?.restoreReconnectIfNeeded() }
                }
            }
        case .fallback:
            applyReleaseViaFallback(source: source, command: .stop) { [weak self] result in
                if result == .applied { self?.host.finishStopForGate() }
            }
        }
    }

    // MARK: - 档位切换

    func requestMode(_ mode: KeepAliveMode, source: GateSource) {
        // 评审 I-1：CLI 来源在确认窗关闭前不取消重连（取消/超时 → 重连继续）；允许后 beforeApply 取消。
        if source != .cli { cancelReconnect() }
        // 任何待确认窗口在状态变化时失效：先程序化取消（cancelled）；mode 切换取消 hold 确认时沿用保护不回滚
        let pendingHold = activeConfirm?.intent.kind == .hold
        suppressPendingHoldRollback = pendingHold
        cancelActiveConfirmation()
        suppressPendingHoldRollback = false
        lastResult = nil
        lastError = nil
        let state = refreshProbe()
        actualGate = reader()
        let path = GatePolicy.path(for: state)
        let command: GateCommand = mode == .battery ? .modeBattery : .modePlugged
        let snapshot = makeSnapshot(serviceState: state)
        guard let plan = GatePolicy.intent(for: command, snapshot: snapshot) else {
            if mode == .plugged, path == .service {
                fireReleaseSweep(source: source, reason: "mode plugged")
            }
            host.applyGateMode(mode)
            return
        }
        var intent = plan
        intent.source = source
        let beforeApply: () -> Void = { [weak self] in self?.cancelReconnect() }
        switch path {
        case .service:
            if mode == .battery {
                if source == .cli {
                    presentHoldConfirmation(intent: intent, beforeApply: beforeApply) { [weak self] result in
                        guard let self else { return }
                        if result == .applied { self.host.applyGateMode(.battery) }
                        else { self.restoreReconnectIfNeeded() }
                    }
                } else {
                    applyHoldViaService(source: source, command: .modeBattery, reason: "mode battery") { [weak self] result in
                        if result == .applied { self?.host.applyGateMode(.battery) }
                        else { self?.restoreReconnectIfNeeded() }
                    }
                }
            } else {
                if source == .cli {
                    presentReleaseConfirmation(intent: intent, beforeApply: beforeApply) { [weak self] result in
                        guard let self else { return }
                        if result == .applied { self.host.applyGateMode(.plugged) }
                        else if result == .failed { self.restoreReconnectIfNeeded() }
                    }
                } else {
                    applyReleaseViaService(source: source, command: .modePlugged, reason: "mode plugged") { [weak self] result in
                        if result == .applied { self?.host.applyGateMode(.plugged) }
                        else { self?.restoreReconnectIfNeeded() }
                    }
                }
            }
        case .fallback:
            if mode == .battery {
                applyHoldViaFallback(source: source, command: .modeBattery) { [weak self] result in
                    if result == .applied { self?.host.applyGateMode(.battery) }
                }
            } else {
                applyReleaseViaFallback(source: source, command: .modePlugged) { [weak self] result in
                    if result == .applied { self?.host.applyGateMode(.plugged) }
                }
            }
        }
    }

    // MARK: - quit / 收尾

    /// CLI quit：返回 true=直接走终止链（回退旧行为 / 无闸可退）；false=已弹确认窗，第二拍立即返回快照。
    func requestQuit(source: GateSource) -> Bool {
        guard source == .cli else { return true }
        // 评审 I-1：确认窗期间不先取消重连——取消/超时后重连继续恢复租约；允许后才在 beforeApply 取消。
        cancelActiveConfirmation()
        lastResult = nil
        lastError = nil
        let state = refreshProbe()
        actualGate = reader()
        let path = GatePolicy.path(for: state)
        let snapshot = makeSnapshot(serviceState: state)
        guard var intent = GatePolicy.intent(for: .quit, snapshot: snapshot), path == .service else {
            // 回退路径沿用 0.3.11（终止链 → 密码窗；取消也照退）；无闸可退直接终止
            return true
        }
        intent.source = .cli
        presentReleaseConfirmation(intent: intent, beforeApply: { [weak self] in
            self?.cancelReconnect()
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .applied:
                self.suppressTerminationRelease = true
                self.host.terminateForGate()
            case .failed:
                // 允许后 release 失败/超时 → invalidate 连接（断连即释放）→ 仍回话退出
                self.client.invalidateLease()
                self.leaseHeld = false
                self.suppressTerminationRelease = true
                self.host.terminateForGate()
            case .cancelled, .timeout:
                break // 服务模式取消/超时 = 不退出
            }
        }
        return false
    }

    /// 退出前收尾（菜单 quit / 信号 / CLI quit 允许后）：服务模式 release（失败/超时 invalidate 后仍回话）；
    /// 回退模式沿用 0.3.11（osascript 收尾，取消也照退）。completion 必达。
    func prepareForTermination(_ completion: @escaping () -> Void) {
        if suppressTerminationRelease {
            suppressTerminationRelease = false
            completion()
            return
        }
        cancelReconnect()
        cancelActiveConfirmation()
        let state = refreshProbe()
        actualGate = reader()
        if state == .ready {
            if leaseHeld || actualGate || applying {
                applyReleaseViaService(source: .termination, command: .quit, reason: "quit") { [weak self] result in
                    if result == .failed {
                        self?.client.invalidateLease()
                        self?.leaseHeld = false
                    }
                    completion()
                }
            } else {
                fireReleaseSweep(source: .termination, reason: "quit", waitForCompletion: true) { _ in completion() }
            }
            return
        }
        // 回退模式：保留 0.3.11 收尾
        if fallback.isApplying {
            fallback.setEnabled(false, whenDone: completion)
            return
        }
        fallback.refresh()
        actualGate = reader()
        if actualGate || fallback.isEnabled {
            fallback.setEnabled(false, whenDone: completion)
        } else {
            completion()
        }
    }

    // MARK: - 自动停止 / 引擎意外退出

    /// 状态变化（自动停止等）先取消待确认与重连。
    func cancelForStateChange() {
        cancelReconnect()
        suppressPendingHoldRollback = false
        cancelActiveConfirmation()
    }

    /// 自动停止（服务 ready）：release（无确认），失败重试 1 次（间隔 0.5s）；回退模式不调用。
    func performAutoStopRelease(reason: String) {
        cancelReconnect()
        cancelActiveConfirmation()
        let state = refreshProbe()
        actualGate = reader()
        guard state == .ready else { return }
        applyReleaseViaService(source: .auto, command: .stop, reason: reason,
                               retryOnceOnFailure: true, completion: nil)
    }

    /// 引擎意外退出/启动失败 phase 沿（.engine）。
    func handleEngineInactive() {
        cancelReconnect()
        cancelActiveConfirmation()
        lastResult = nil
        lastError = nil
        let state = refreshProbe()
        actualGate = reader()
        let path = GatePolicy.path(for: state)
        if path == .service {
            if leaseHeld || actualGate || applying {
                applyReleaseViaService(source: .engine, command: .stop, reason: "engine-inactive") { _ in }
            } else {
                fireReleaseSweep(source: .engine, reason: "engine-inactive", completion: { _ in })
            }
        } else if actualGate || fallback.isEnabled {
            applyReleaseViaFallback(source: .engine, command: .stop) { _ in }
        }
    }

    // MARK: - 残留清理（菜单「恢复系统睡眠默认」）

    func clearResidualGate(source: GateSource = .menu) {
        cancelReconnect()
        cancelActiveConfirmation()
        lastResult = nil
        lastError = nil
        let state = refreshProbe()
        actualGate = reader()
        let path = GatePolicy.path(for: state)
        let snapshot = makeSnapshot(serviceState: state)
        if path == .service {
            if GatePolicy.needRelease(snapshot) {
                applyReleaseViaService(source: .menu, command: .stop, reason: "residual") { _ in }
            } else {
                fireReleaseSweep(source: .menu, reason: "residual")
            }
        } else if actualGate || fallback.isEnabled {
            applyReleaseViaFallback(source: .menu, command: .stop) { _ in }
        }
    }

    // MARK: - 启动自动恢复门（§4.2）

    /// 现读服务状态与 daemon desired（启动恢复决策前必须现读一次 state，不复用旧缓存）。
    func resumeProbe() -> (state: GateServiceState, desired: Bool?) {
        let state = refreshProbe()
        guard state == .ready else {
            setDaemonDesired(nil)
            return (state, nil)
        }
        guard let reply = client.readState() else {
            setDaemonDesired(nil)
            return (state, nil)
        }
        setDaemonDesired(reply.desired)
        return (state, reply.desired)
    }

    /// 评估启动恢复并签发许可票据（评审 C-2）：票据绑定本次评估的 mode / 路径 / desired，
    /// 只能被该次 `.resume` 启动进入 running 时消费一次；重试必须重新调用本方法（重读 desired 与 mode）。
    @discardableResult
    func evaluateResume(localResumeKey: Bool, preflightOK: Bool) -> (decision: GateResumeDecision, desired: Bool?) {
        let probe = resumeProbe()
        let mode = host.keepAliveMode
        let decision = GatePolicy.resumeDecision(
            localResumeKey: localResumeKey,
            serviceState: probe.state,
            desired: probe.desired,
            keepAliveMode: mode,
            preflightOK: preflightOK
        )
        resumeTicket = GateResumeTicket(
            decision: decision,
            mode: mode,
            serviceState: probe.state,
            desired: probe.desired
        )
        return (decision, probe.desired)
    }

    // MARK: - 确认窗

    private func presentHoldConfirmation(intent: GateIntent, beforeApply: (() -> Void)? = nil,
                                         completion: @escaping (GateOperationResult) -> Void) {
        let request = GateConfirmRequest(intent: intent, requestText: intent.requestText, source: .cli)
        presentConfirmation(request) { [weak self] confirmResult in
            guard let self else { return }
            switch confirmResult {
            case .applied:
                self.actualGate = self.reader()
                // 允许后复验：leaseWanted 仍真且未持有（这里以 keepAliveOn 覆盖 starting→running 的建屏窗；
                // mode battery 的目标档就是 battery，当前档可能是 plugged）；评审 M-5：同时复验 preflightOK。
                let targetIsBattery = intent.command == .modeBattery || self.host.keepAliveMode == .battery
                guard targetIsBattery, self.host.keepAliveOn, !self.leaseHeld, self.host.preflightOK else {
                    self.log("gate-write path=service action=hold source=\(intent.source.rawValue) result=cancelled")
                    self.lastResult = .cancelled
                    completion(.cancelled)
                    return
                }
                beforeApply?()
                self.applyHoldViaService(source: intent.source, command: intent.command, reason: intent.reason, completion: completion)
            case .cancelled, .failed:
                self.log("gate-write path=service action=hold source=\(intent.source.rawValue) result=cancelled")
                self.lastResult = .cancelled
                completion(.cancelled)
            case .timeout:
                self.log("gate-write path=service action=hold source=\(intent.source.rawValue) result=timeout")
                self.lastResult = .timeout
                completion(.timeout)
            }
        }
    }

    private func presentReleaseConfirmation(intent: GateIntent, beforeApply: (() -> Void)? = nil,
                                            completion: @escaping (GateOperationResult) -> Void) {
        let request = GateConfirmRequest(intent: intent, requestText: intent.requestText, source: .cli)
        presentConfirmation(request) { [weak self] confirmResult in
            guard let self else { return }
            switch confirmResult {
            case .applied:
                self.actualGate = self.reader()
                // 允许后复验：确实存在需撤的租约/闸（重连在途时 applying=true 仍算需撤；复验后才取消重连）
                guard self.leaseHeld || self.actualGate || self.applying else {
                    self.log("gate-write path=service action=release source=\(intent.source.rawValue) result=cancelled")
                    self.lastResult = .cancelled
                    completion(.cancelled)
                    return
                }
                beforeApply?()
                self.applyReleaseViaService(source: intent.source, command: intent.command, reason: intent.reason, completion: completion)
            case .cancelled, .failed:
                self.log("gate-write path=service action=release source=\(intent.source.rawValue) result=cancelled")
                self.lastResult = .cancelled
                completion(.cancelled)
            case .timeout:
                self.log("gate-write path=service action=release source=\(intent.source.rawValue) result=timeout")
                self.lastResult = .timeout
                completion(.timeout)
            }
        }
    }

    /// 展示确认请求（异步起窗：不阻塞 CLI 第二拍立即返回快照；单窗替换由 presenter 承担）。
    private func presentConfirmation(_ request: GateConfirmRequest, continuation: @escaping (GateOperationResult) -> Void) {
        if let old = activeConfirm {
            // 旧确认以 replaced=取消 结束（新请求替换）
            finishConfirmation(id: old.id, result: .replaced)
        }
        activeConfirm = request
        confirmationContinuation = continuation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeConfirm?.id == request.id else { return }
            self.presenter.present(request) { [weak self] result in
                self?.finishConfirmation(id: request.id, result: result)
            }
        }
    }

    private func finishConfirmation(id: UUID, result: GateConfirmResult) {
        guard let request = activeConfirm, request.id == id else { return }
        activeConfirm = nil
        let continuation = confirmationContinuation
        confirmationContinuation = nil
        log("gate-confirm action=\(request.action) source=\(request.requestText) result=\(result.rawValue)")
        continuation?(result.terminalResult)
    }

    /// 程序化取消当前确认窗（前置条件失效）：以 cancelled 结束并关闭窗口。
    private func cancelActiveConfirmation() {
        guard let request = activeConfirm else { return }
        presenter.cancelCurrent()
        finishConfirmation(id: request.id, result: .cancelled)
    }

    // MARK: - 服务路径执行

    private func applyHoldViaService(source: GateSource, command: GateCommand, reason: String,
                                     completion: @escaping (GateOperationResult) -> Void) {
        applying = true
        lastResult = nil
        lastError = nil
        // 评审 C-2：.resume 在真正发 hold 前必须现读 daemon state.desired；非 true 一律不 hold（fail-closed）。
        // 调用方 handleResumeEnteredRunning 已核票据；这里再核一次防止放行后又变（desired=false/读取失败都不发 XPC）。
        if source == .resume {
            guard let stateReply = client.readState(),
                  stateReply.protocolVersion == GateProtocol.version, stateReply.ok else {
                applying = false
                setDaemonDesired(nil)
                log("resume-deferred reason=desired-unknown")
                lastResult = .failed
                completion(.failed)
                return
            }
            setDaemonDesired(stateReply.desired)
            guard stateReply.desired else {
                applying = false
                log("resume-denied reason=desired-false")
                lastResult = .failed
                completion(.failed)
                return
            }
        }
        let xpcReason = GatePolicy.xpcReason(source: source, reason: reason)
        client.hold(reason: xpcReason) { [weak self] reply in
            guard let self else { completion(.failed); return }
            self.applying = false
            self.actualGate = self.reader()
            self.leaseHeld = self.client.leaseHeld
            guard let reply else {
                self.updateServiceState(.unavailable)
                self.lastError = "掌闸服务未响应"
                self.lastResult = .failed
                self.log("gate-write path=service action=hold source=\(source.rawValue) result=failed")
                completion(.failed)
                return
            }
            if reply.protocolVersion != GateProtocol.version || reply.errorCode == GateErrorCode.unsupportedProtocol.rawValue {
                self.updateServiceState(.mismatch)
                self.setDaemonDesired(reply.desired)
                self.leaseHeld = false
                self.lastError = "掌闸服务协议不匹配"
                self.lastResult = .failed
                self.log("gate-write path=service action=hold source=\(source.rawValue) result=failed")
                completion(.failed)
                return
            }
            if reply.ok {
                self.updateServiceState(.ready)
                self.setDaemonDesired(reply.desired)
                self.leaseHeld = reply.leaseHeld
                self.lastResult = .applied
                self.log("gate-write path=service action=hold source=\(source.rawValue) result=applied")
                completion(.applied)
            } else {
                self.updateServiceState(.unavailable)
                // 评审 M-5：失败回复也更新 daemonDesired（须在 updateServiceState(.unavailable) 清零之后写）
                self.setDaemonDesired(reply.desired)
                self.leaseHeld = reply.leaseHeld
                self.lastError = reply.message.isEmpty ? reply.errorCode : reply.message
                self.lastResult = .failed
                self.log("gate-write path=service action=hold source=\(source.rawValue) result=failed")
                completion(.failed)
            }
        }
    }

    private func applyReleaseViaService(source: GateSource, command: GateCommand, reason: String,
                                        retryOnceOnFailure: Bool = false,
                                        completion: ((GateOperationResult) -> Void)? = nil) {
        applying = true
        lastResult = nil
        lastError = nil
        let xpcReason = GatePolicy.xpcReason(source: source, reason: reason)
        client.release(reason: xpcReason) { [weak self] reply in
            guard let self else { completion?(.failed); return }
            self.applying = false
            self.actualGate = self.reader()
            self.leaseHeld = self.client.leaseHeld
            var succeeded = false
            if let reply, reply.protocolVersion == GateProtocol.version, reply.errorCode != GateErrorCode.unsupportedProtocol.rawValue {
                self.setDaemonDesired(reply.desired)
                self.leaseHeld = reply.leaseHeld
                if reply.ok {
                    self.updateServiceState(.ready)
                    succeeded = true
                } else {
                    self.lastError = reply.message.isEmpty ? reply.errorCode : reply.message
                }
            } else {
                if let reply, reply.protocolVersion != GateProtocol.version || reply.errorCode == GateErrorCode.unsupportedProtocol.rawValue {
                    self.updateServiceState(.mismatch)
                } else {
                    self.updateServiceState(.unavailable)
                }
                self.lastError = "掌闸服务未响应"
            }
            if succeeded {
                self.lastResult = .applied
                self.log("gate-write path=service action=release source=\(source.rawValue) result=applied")
                completion?(.applied)
                return
            }
            self.lastResult = .failed
            self.log("gate-write path=service action=release source=\(source.rawValue) result=failed")
            if source == .auto {
                self.log("auto-release-failed")
                if retryOnceOnFailure {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        self?.applyReleaseViaService(source: .auto, command: command, reason: reason,
                                                     retryOnceOnFailure: false, completion: completion)
                    }
                    return
                }
            }
            completion?(.failed)
        }
    }

    /// 仅清 desired 的 release-sweep（不弹窗、不改闸）；waitForCompletion=true 时用于退出收尾。
    private func fireReleaseSweep(source: GateSource, reason: String,
                                  waitForCompletion: Bool = false,
                                  completion: ((GateOperationResult) -> Void)? = nil) {
        let xpcReason = GatePolicy.xpcReason(source: source, reason: reason)
        if waitForCompletion {
            applying = true
            lastResult = nil
            lastError = nil
        }
        client.release(reason: xpcReason) { [weak self] reply in
            guard let self else { completion?(.failed); return }
            if waitForCompletion { self.applying = false }
            self.actualGate = self.reader()
            self.leaseHeld = self.client.leaseHeld
            var succeeded = false
            if let reply, reply.protocolVersion == GateProtocol.version, reply.errorCode != GateErrorCode.unsupportedProtocol.rawValue {
                self.setDaemonDesired(reply.desired)
                self.leaseHeld = reply.leaseHeld
                if reply.ok {
                    self.updateServiceState(.ready)
                    succeeded = true
                } else {
                    self.lastError = reply.message.isEmpty ? reply.errorCode : reply.message
                }
            } else if reply != nil {
                self.updateServiceState(.mismatch)
            } else {
                self.updateServiceState(.unavailable)
            }
            if let completion {
                if succeeded {
                    self.lastResult = .applied
                    self.log("gate-write path=service action=release source=\(source.rawValue) result=applied")
                    completion(.applied)
                } else {
                    self.lastResult = .failed
                    self.log("gate-write path=service action=release source=\(source.rawValue) result=failed")
                    completion(.failed)
                }
            }
        }
    }

    // MARK: - 回退路径执行（osascript）

    private func applyHoldViaFallback(source: GateSource, command: GateCommand,
                                      completion: @escaping (GateOperationResult) -> Void) {
        fallback.refresh()
        actualGate = reader()
        if actualGate {
            completion(.applied)
            return
        }
        applying = true
        lastResult = nil
        lastError = nil
        fallback.setEnabled(true) { [weak self] in
            guard let self else { completion(.failed); return }
            self.applying = false
            self.fallback.refresh()
            self.actualGate = self.reader()
            if self.actualGate {
                self.lastResult = .applied
                self.log("gate-write path=osascript action=hold source=\(source.rawValue) result=applied")
                completion(.applied)
            } else {
                let message = self.fallback.lastError
                self.lastError = message
                let cancelled = message?.contains("已取消") == true
                self.lastResult = cancelled ? .cancelled : .failed
                self.log("gate-write path=osascript action=hold source=\(source.rawValue) result=\(cancelled ? "cancelled" : "failed")")
                completion(cancelled ? .cancelled : .failed)
            }
        }
    }

    private func applyReleaseViaFallback(source: GateSource, command: GateCommand,
                                         completion: @escaping (GateOperationResult) -> Void) {
        fallback.refresh()
        actualGate = reader()
        applying = true
        lastResult = nil
        lastError = nil
        fallback.setEnabled(false) { [weak self] in
            guard let self else { completion(.failed); return }
            self.applying = false
            self.fallback.refresh()
            self.actualGate = self.reader()
            if !self.actualGate {
                self.lastResult = .applied
                self.log("gate-write path=osascript action=release source=\(source.rawValue) result=applied")
                completion(.applied)
            } else {
                let message = self.fallback.lastError
                self.lastError = message
                let cancelled = message?.contains("已取消") == true
                self.lastResult = cancelled ? .cancelled : .failed
                self.log("gate-write path=osascript action=release source=\(source.rawValue) result=\(cancelled ? "cancelled" : "failed")")
                completion(cancelled ? .cancelled : .failed)
            }
        }
    }

    // MARK: - 租约失联重连（§4.2；须 daemon desired=true）

    private func handleLeaseLost() {
        leaseHeld = false
        if maintenance { return }
        guard host.keepAliveMode == .battery, host.isProtecting else { return }
        startReconnect()
    }

    private func startReconnect() {
        reconnectGeneration += 1
        let generation = reconnectGeneration
        reconnectActive = true
        applying = true
        lastResult = nil
        scheduleReconnectAttempt(generation: generation, attempt: 0)
    }

    private func scheduleReconnectAttempt(generation: Int, attempt: Int) {
        guard generation == reconnectGeneration else { return }
        guard attempt < reconnectDelays.count else {
            failReconnect(generation: generation)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + reconnectDelays[attempt]) { [weak self] in
            guard let self, generation == self.reconnectGeneration else { return }
            guard !self.maintenance, self.host.keepAliveMode == .battery, self.host.isProtecting else {
                self.finishReconnectCleanup(generation: generation)
                return
            }
            let state = self.refreshProbe()
            self.actualGate = self.reader()
            guard state == .ready else {
                self.scheduleReconnectAttempt(generation: generation, attempt: attempt + 1)
                return
            }
            guard let reply = self.client.readState(),
                  reply.protocolVersion == GateProtocol.version, reply.ok else {
                self.setDaemonDesired(nil)
                self.scheduleReconnectAttempt(generation: generation, attempt: attempt + 1)
                return
            }
            self.setDaemonDesired(reply.desired)
            guard GatePolicy.shouldReconnectHold(desired: reply.desired) else {
                // 授权已被显式撤销（desired=false）→ 不 hold，走失败回滚
                self.failReconnect(generation: generation)
                return
            }
            self.applyHoldViaService(source: .reconnect, command: .start, reason: "reconnect") { [weak self] result in
                guard let self, generation == self.reconnectGeneration else { return }
                switch result {
                case .applied:
                    self.reconnectActive = false
                    self.applying = false
                    self.lastResult = .applied
                    self.leaseHeld = true
                    self.log("gate-lease-restored")
                case .failed, .cancelled, .timeout:
                    self.applyInFlightReconnectCleanup(generation: generation)
                    self.scheduleReconnectAttempt(generation: generation, attempt: attempt + 1)
                }
            }
        }
    }

    private func applyInFlightReconnectCleanup(generation: Int) {
        guard generation == reconnectGeneration else { return }
        if self.host.keepAliveMode == .battery, self.host.isProtecting {
            self.applying = true
            self.lastResult = nil
        }
    }

    private func failReconnect(generation: Int) {
        guard generation == reconnectGeneration else { return }
        reconnectActive = false
        applying = false
        // 回滚前先取消待确认窗口（前置条件已失效：保活将被回滚）
        cancelActiveConfirmation()
        guard host.keepAliveMode == .battery, host.isProtecting else { return }
        host.finishStopForGate()
        lastResult = .failed
        log("gate-lease-lost action=rollback")
        host.postGateNotification(title: "ClamAwake 已停止保活", body: "掌闸服务不可用，已停止保活并恢复系统睡眠")
        // 尽力发一次显式 release（不可达则记日志；desired 保留上次授权值，待下次显式操作/对账）
        client.release(reason: "reconnect:rollback") { [weak self] reply in
            guard let self else { return }
            self.actualGate = self.reader()
            self.leaseHeld = self.client.leaseHeld
            if let reply, reply.protocolVersion == GateProtocol.version, reply.ok {
                self.setDaemonDesired(reply.desired)
                self.updateServiceState(.ready)
            } else if reply == nil {
                self.updateServiceState(.unavailable)
            }
        }
    }

    private func finishReconnectCleanup(generation: Int) {
        guard generation == reconnectGeneration else { return }
        reconnectActive = false
        applying = false
    }

    /// 取消重连：递增 generation 使已排程的重试失效；若重连在途（applying 由它置位）一并复位。
    private func cancelReconnect() {
        reconnectGeneration += 1
        if reconnectActive {
            reconnectActive = false
            applying = false
            // 若重连 hold 正在途：主动丢弃租约连接，避免其迟到成功后在取消后重新持闸
            client.invalidateLease()
            leaseHeld = false
        }
    }

    /// 评审 I-1：确认窗取消时不取消重连（重连继续恢复租约）；只有「用户允许后撤闸/换档失败」
    /// 或非 CLI 直执行失败时，若保活仍在 battery 且无租约/无闸，重新进入重连，避免失联态。
    private func restoreReconnectIfNeeded() {
        guard !maintenance, !reconnectActive else { return }
        guard host.keepAliveMode == .battery, host.isProtecting, !leaseHeld else { return }
        actualGate = reader()
        guard !actualGate else { return }
        guard serviceState == .ready || serviceState == .unavailable else { return }
        startReconnect()
    }

    // MARK: - in-app 安装 / 修复 / 卸载（§6.5；经 osascript 调 gate-service.sh）

    static func gateServiceScriptPath() -> String {
        if let resource = Bundle.main.resourceURL?
            .appendingPathComponent("Gate").appendingPathComponent("gate-service.sh").path,
           FileManager.default.isExecutableFile(atPath: resource) {
            return resource
        }
        return Bundle.main.bundlePath + "/Contents/Resources/Gate/gate-service.sh"
    }

    static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func buildInstallCommand(appPath: String, scriptPath: String, wasGateOn: Bool, desired: Bool) -> String {
        let args = [
            shellSingleQuote(scriptPath), "install", "--in-app", "--app", shellSingleQuote(appPath),
            "--was-gate-on", wasGateOn ? "1" : "0", "--desired", desired ? "1" : "0",
        ]
        return args.joined(separator: " ")
    }

    static func buildUninstallCommand(scriptPath: String, wasGateOn: Bool) -> String {
        [
            shellSingleQuote(scriptPath), "uninstall", "--was-gate-on", wasGateOn ? "1" : "0",
        ].joined(separator: " ")
    }

    static func buildAdminAppleScript(command: String, prompt: String) -> String {
        "do shell script \(appleScriptString(command)) with administrator privileges with prompt \(appleScriptString(prompt))"
    }

    static func isAdminCancelled(_ output: String) -> Bool {
        output.contains("User canceled") || output.contains("用户已取消") || output.contains("(-128)")
    }

    static func shortError(_ output: String) -> String {
        let line = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .last(where: { !$0.isEmpty }) ?? ""
        return line.count > 120 ? String(line.prefix(120)) : line
    }

    /// 默认管理员执行器：osascript -e <script>，捕获退出码与 stderr+stdout。
    static func runAdminScript(_ script: String, completion: @escaping (Int32, String) -> Void) {
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            var exitCode: Int32 = 1
            var output = ""
            do {
                try process.run()
                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                exitCode = process.terminationStatus
                output = (String(data: outData, encoding: .utf8) ?? "") + "\n" + (String(data: errData, encoding: .utf8) ?? "")
            } catch {
                output = error.localizedDescription
            }
            DispatchQueue.main.async { completion(exitCode, output) }
        }
    }

    func installService(repair: Bool = false) {
        guard !maintenance else { return }
        cancelReconnect()
        cancelActiveConfirmation()
        lastResult = nil
        lastError = nil
        actualGate = reader()
        let leaseWanted = host.keepAliveMode == .battery && host.isProtecting
        let wasGateOn = !host.keepAliveOn && actualGate
        let desired = leaseHeld || (host.keepAliveMode == .battery && host.isProtecting && actualGate)
        maintenance = true
        let command = Self.buildInstallCommand(
            appPath: Bundle.main.bundlePath,
            scriptPath: Self.gateServiceScriptPath(),
            wasGateOn: wasGateOn,
            desired: desired
        )
        let prompt = repair
            ? "ClamAwake 需要管理员权限来修复掌闸服务（重新授权）"
            : "ClamAwake 需要管理员权限来安装掌闸服务（一次授权，之后开关免密）"
        let script = Self.buildAdminAppleScript(command: command, prompt: prompt)
        adminRunner(script) { [weak self] exitCode, output in
            guard let self else { return }
            guard exitCode == 0 else {
                let cancelled = Self.isAdminCancelled(output)
                self.log("gate-install result=\(cancelled ? "cancelled" : "failed")")
                self.maintenance = false
                if cancelled {
                    self.host.postGateNotification(title: "ClamAwake 掌闸服务", body: "已取消，未改动")
                } else {
                    self.lastError = "掌闸服务\(repair ? "修复" : "安装")失败：\(Self.shortError(output))"
                    self.host.postGateNotification(title: "ClamAwake 掌闸服务", body: "安装失败，请查看日志")
                    self.rollbackAfterMaintenanceFailure(leaseWanted: leaseWanted)
                }
                return
            }
            self.waitForServiceReady(timeout: 3.0) { ready in
                self.finishInstallFlow(ready: ready, leaseWanted: leaseWanted)
            }
        }
    }

    private func waitForServiceReady(timeout: TimeInterval, completion: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func attempt() {
            let state = refreshProbe()
            if state == .ready {
                completion(true)
                return
            }
            if Date() >= deadline {
                completion(false)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { attempt() }
        }
        attempt()
    }

    private func finishInstallFlow(ready: Bool, leaseWanted: Bool) {
        guard ready else {
            if leaseWanted { log("gate-adopt result=failed") }
            log("gate-install result=failed")
            lastError = "掌闸服务未就绪（已回退管理员密码）；请重试修复…"
            maintenance = false
            if leaseWanted { rollbackIfProtectionLost() }
            return
        }
        if leaseWanted && !leaseHeld {
            // adopt 前必须现读 daemon state（读不到 fail-closed）
            guard let reply = client.readState(), reply.protocolVersion == GateProtocol.version, reply.ok else {
                setDaemonDesired(nil)
                log("gate-adopt result=failed")
                log("gate-install result=failed")
                lastError = "掌闸服务未就绪（adopt 未完成）；请重试修复…"
                maintenance = false
                rollbackIfProtectionLost()
                return
            }
            setDaemonDesired(reply.desired)
            applyHoldViaService(source: .maintenance, command: .start, reason: "maintenance") { [weak self] result in
                guard let self else { return }
                self.maintenance = false
                if result == .applied {
                    self.log("gate-adopt result=ok")
                    self.log("gate-install result=ok")
                    self.lastResult = .applied
                } else {
                    self.log("gate-adopt result=failed")
                    self.log("gate-install result=failed")
                    self.lastError = "掌闸服务接管失败（已回退管理员密码）；请重试修复…"
                    self.rollbackIfProtectionLost()
                }
            }
            return
        }
        if leaseHeld { log("gate-adopt result=ok") }
        maintenance = false
        log("gate-install result=ok")
    }

    /// 安装/修复/adopt 失败后：闸仍 on（回退闸未丢）则继续运行；否则回滚保活并尽力 release 清 desired。
    private func rollbackIfProtectionLost() {
        actualGate = reader()
        guard host.keepAliveMode == .battery, host.isProtecting else { return }
        if actualGate && !leaseHeld { return }
        host.finishStopForGate()
        lastResult = .failed
        client.release(reason: "maintenance:rollback") { [weak self] reply in
            guard let self else { return }
            self.actualGate = self.reader()
            self.leaseHeld = self.client.leaseHeld
            if let reply, reply.protocolVersion == GateProtocol.version, reply.ok {
                self.setDaemonDesired(reply.desired)
            }
        }
        host.postGateNotification(title: "ClamAwake 已停止保活", body: "掌闸服务不可用，已停止保活并恢复系统睡眠")
    }

    private func rollbackAfterMaintenanceFailure(leaseWanted: Bool) {
        actualGate = reader()
        guard leaseWanted else { return }
        if leaseHeld && actualGate { return }
        rollbackIfProtectionLost()
    }

    func uninstallService() {
        guard !maintenance else { return }
        cancelReconnect()
        cancelActiveConfirmation()
        lastResult = nil
        lastError = nil
        actualGate = reader()
        let batteryProtecting = host.keepAliveMode == .battery && host.isProtecting
        if batteryProtecting {
            guard uninstallPrompt() else {
                host.postGateNotification(title: "ClamAwake 掌闸服务", body: "已取消，未改动")
                return
            }
            let state = refreshProbe()
            actualGate = reader()
            if state == .ready && (leaseHeld || actualGate || applying) {
                applyReleaseViaService(source: .menu, command: .stop, reason: "uninstall") { [weak self] result in
                    guard let self else { return }
                    guard result == .applied else {
                        self.lastError = "撤闸未完成，已取消卸载"
                        return
                    }
                    self.host.finishStopForGate()
                    self.runUninstallScript()
                }
                return
            }
            if state != .ready && (actualGate || fallback.isEnabled) {
                applyReleaseViaFallback(source: .menu, command: .stop) { [weak self] result in
                    guard let self else { return }
                    guard result == .applied else {
                        self.lastError = "撤闸未完成，已取消卸载"
                        return
                    }
                    self.host.finishStopForGate()
                    self.runUninstallScript()
                }
                return
            }
            host.finishStopForGate()
            runUninstallScript()
            return
        }
        // plugged 保护中/未保护：不打断，直接卸载（残留闸由 --was-gate-on 清）
        runUninstallScript()
    }

    private func runUninstallScript() {
        maintenance = true
        actualGate = reader()
        let command = Self.buildUninstallCommand(
            scriptPath: Self.gateServiceScriptPath(),
            wasGateOn: actualGate
        )
        let prompt = "ClamAwake 需要管理员权限来卸载掌闸服务并恢复系统默认睡眠"
        let script = Self.buildAdminAppleScript(command: command, prompt: prompt)
        adminRunner(script) { [weak self] exitCode, output in
            guard let self else { return }
            self.maintenance = false
            let state = self.refreshProbe()
            self.actualGate = self.reader()
            if exitCode == 0 {
                self.leaseHeld = false
                self.setDaemonDesired(nil)
                self.log("gate-install result=ok")
                if state == .ready {
                    self.lastError = "掌闸服务卸载后仍可探测到（请重试卸载）"
                }
                self.host.postGateNotification(title: "ClamAwake 掌闸服务", body: "已卸载：电池档开关将回退为管理员密码授权")
            } else if Self.isAdminCancelled(output) {
                self.log("gate-install result=cancelled")
                self.host.postGateNotification(title: "ClamAwake 掌闸服务", body: "已取消，未改动")
            } else {
                self.log("gate-install result=failed")
                self.lastError = "卸载掌闸服务失败：\(Self.shortError(output))"
                self.host.postGateNotification(title: "ClamAwake 掌闸服务", body: "卸载失败，请查看日志")
            }
        }
    }
}
