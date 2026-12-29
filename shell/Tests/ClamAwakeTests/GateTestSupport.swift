import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwake

// 开关免密 B App 侧单测夹具（全部注入：不碰真实 pmset / 系统目录 / 真实 XPC / 真实 NSAlert）。

func pumpRunLoop(_ interval: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(interval))
}

@discardableResult
func waitUntil(timeout: TimeInterval = 3.0, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        pumpRunLoop(0.02)
    }
    return condition()
}

final class GateTestHost: GateControllerHost {
    var keepAliveMode: KeepAliveMode = .battery
    var keepAliveOn: Bool = false
    var isProtecting: Bool = false
    var preflightOK: Bool = true
    var finishStopCalls = 0
    var terminateCalls = 0
    var appliedModes: [KeepAliveMode] = []
    var notifications: [(title: String, body: String)] = []
    var onFinishStop: (() -> Void)?
    var onTerminate: (() -> Void)?

    func applyGateMode(_ mode: KeepAliveMode) {
        appliedModes.append(mode)
        keepAliveMode = mode
    }

    func finishStopForGate() {
        finishStopCalls += 1
        keepAliveOn = false
        isProtecting = false
        onFinishStop?()
    }

    func terminateForGate() {
        terminateCalls += 1
        onTerminate?()
    }

    func postGateNotification(title: String, body: String) {
        notifications.append((title, body))
    }
}

final class GateTestClient: GateServicing {
    var leaseHeld: Bool = false
    var onLeaseLost: (() -> Void)?
    var probeResult: GateServiceState = .ready
    var probeQueue: [GateServiceState] = []
    var stateReply: GateReply? = GateReply(ok: true, leaseHeld: false, leaseCount: 0,
                                           gateOn: false, gateOwned: false, desired: false)
    var stateQueue: [GateReply?] = []
    var readStateCalls = 0
    var probeCalls = 0

    var holdReply: GateReply? = GateReply(ok: true, leaseHeld: true, leaseCount: 1,
                                          gateOn: true, gateOwned: true, desired: true)
    var holdReplyQueue: [GateReply?] = []
    var releaseReply: GateReply? = GateReply(ok: true, leaseHeld: false, leaseCount: 0,
                                             gateOn: false, gateOwned: false, desired: false, gateCleared: true)
    var releaseReplyQueue: [GateReply?] = []
    var holdCalls: [String] = []
    var releaseCalls: [String] = []
    var invalidateLeaseCalls = 0
    var autoCompleteHold = true
    var autoCompleteRelease = true
    var onHold: (() -> Void)?
    var onRelease: (() -> Void)?
    private var pendingHold: ((GateReply?) -> Void)?
    private var pendingRelease: ((GateReply?) -> Void)?

    func probe() -> GateServiceState {
        probeCalls += 1
        if !probeQueue.isEmpty { return probeQueue.removeFirst() }
        return probeResult
    }

    func readState() -> GateReply? {
        readStateCalls += 1
        if !stateQueue.isEmpty { return stateQueue.removeFirst() }
        return stateReply
    }

    func hold(reason: String, completion: @escaping (GateReply?) -> Void) {
        holdCalls.append(reason)
        let reply: GateReply? = holdReplyQueue.isEmpty ? holdReply : holdReplyQueue.removeFirst()
        if autoCompleteHold {
            finishHold(reply, completion: completion)
        } else {
            pendingHold = { [weak self] manual in
                self?.finishHold(manual, completion: completion)
            }
        }
    }

    private func finishHold(_ reply: GateReply?, completion: (GateReply?) -> Void) {
        if let reply {
            leaseHeld = reply.ok && reply.leaseHeld
            if reply.ok { onHold?() }
        } else {
            leaseHeld = false
        }
        completion(reply)
    }

    func completeHold(_ reply: GateReply?) {
        let callback = pendingHold
        pendingHold = nil
        callback?(reply)
    }

    func release(reason: String, completion: @escaping (GateReply?) -> Void) {
        releaseCalls.append(reason)
        let reply: GateReply? = releaseReplyQueue.isEmpty ? releaseReply : releaseReplyQueue.removeFirst()
        if autoCompleteRelease {
            finishRelease(reply, completion: completion)
        } else {
            pendingRelease = { [weak self] manual in
                self?.finishRelease(manual, completion: completion)
            }
        }
    }

    private func finishRelease(_ reply: GateReply?, completion: (GateReply?) -> Void) {
        if let reply {
            leaseHeld = reply.ok ? reply.leaseHeld : false
            if reply.ok { onRelease?() }
        } else {
            leaseHeld = false
        }
        completion(reply)
    }

    func completeRelease(_ reply: GateReply?) {
        let callback = pendingRelease
        pendingRelease = nil
        callback?(reply)
    }

    func invalidateLease() {
        invalidateLeaseCalls += 1
        leaseHeld = false
    }

    /// 模拟服务端/内核断连（daemon 崩溃）：清 leaseHeld 并触发 onLeaseLost。
    func simulateLeaseLost() {
        let wasHeld = leaseHeld
        leaseHeld = false
        if wasHeld { onLeaseLost?() }
    }
}

final class GateTestPresenter: ConfirmationPresenting {
    private(set) var requests: [GateConfirmRequest] = []
    private(set) var cancelCalls = 0
    var autoAnswer: GateConfirmResult?
    private var pending: (request: GateConfirmRequest, completion: (GateConfirmResult) -> Void)?

    func present(_ request: GateConfirmRequest, completion: @escaping (GateConfirmResult) -> Void) {
        requests.append(request)
        if let current = pending {
            pending = nil
            current.completion(.replaced)
        }
        if let autoAnswer {
            completion(autoAnswer)
            return
        }
        pending = (request, completion)
    }

    func cancelCurrent() {
        cancelCalls += 1
        guard let current = pending else { return }
        pending = nil
        current.completion(.cancelled)
    }

    var pendingRequest: GateConfirmRequest? { pending?.request }

    func allow() { resume(.allowed) }
    func cancel() { resume(.cancelled) }
    func timeout() { resume(.timeout) }

    private func resume(_ result: GateConfirmResult) {
        guard let current = pending else {
            XCTFail("没有待应答的确认窗")
            return
        }
        pending = nil
        current.completion(result)
    }
}

final class GateTestFallback: FallbackGateExecuting {
    var isEnabled = false
    var isApplying = false
    var lastError: String?
    var refreshCalls = 0
    var setCalls: [Bool] = []
    var cancelNext = false
    var failNext = false
    var onWrite: ((Bool) -> Void)?

    func refresh() {
        refreshCalls += 1
    }

    func setEnabled(_ on: Bool, whenDone: (() -> Void)?) {
        setCalls.append(on)
        if cancelNext {
            cancelNext = false
            lastError = "已取消：未修改系统睡眠设置"
            // 取消：系统状态不变（不回写假闸真值）
            isEnabled = on == false ? true : false
        } else if failNext {
            failNext = false
            lastError = "pmset 修改失败：simulated"
            isEnabled = on == false ? true : false
        } else {
            isEnabled = on
            lastError = nil
            onWrite?(on)
        }
        whenDone?()
    }
}

/// 世界状态：host/client/presenter/fallback + 假闸写入真值（reader 与 fake 共用）。
final class GateTestWorld {
    let host = GateTestHost()
    let client = GateTestClient()
    let presenter = GateTestPresenter()
    let fallback = GateTestFallback()
    var gateOn: Bool = false
    var logs: [String] = []
    var adminHandler: ((String, @escaping (Int32, String) -> Void) -> Void)?
    private(set) var controller: GateController!

    init(serviceState: GateServiceState = .ready, gateOn: Bool = false) {
        self.gateOn = gateOn
        client.probeResult = serviceState
        client.leaseHeld = false
        let gateBox = self
        client.onHold = { gateBox.gateOn = true }
        client.onRelease = { gateBox.gateOn = false }
        fallback.onWrite = { on in gateBox.gateOn = on }
        controller = GateController(
            host: host,
            client: client,
            presenter: presenter,
            fallback: fallback,
            actualGateReader: { gateBox.gateOn },
            logger: { gateBox.logs.append($0) },
            adminRunner: { script, completion in
                if let handler = gateBox.adminHandler {
                    handler(script, completion)
                } else {
                    completion(0, "")
                }
            },
            uninstallPrompt: { true }
        )
    }

    func logsMatching(_ needle: String) -> [String] {
        logs.filter { $0.contains(needle) }
    }
}
