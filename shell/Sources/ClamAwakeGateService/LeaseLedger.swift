// ClamAwake 开关免密 B — 纯租约状态机（无 XPC；writer/store/日志注入，可单测）
// GPL-3.0，见仓库 LICENSE
//
// 租约 = 一条已激活连接上的 (connection, held) 状态；lease_count = 当前持有租约的连接数。
// desired = 自动恢复授权（root state）：只由显式 hold / 显式 release（count 归零，含 sweep）改变；
// 断连、SIGTERM、daemon 重启、启动对账都不改 desired（state 损坏/缺失 → 按 false 安全方向）。
// 所有方法必须在同一串行队列上调用（GateDaemon 保证）；文件内自加锁防止误用（重入锁）。

import Foundation
import ClamAwakeGateCore

public struct LeaseSnapshot: Equatable, Sendable {
    public var leaseHeld: Bool
    public var leaseCount: Int
    public var gateOwned: Bool
    public var desired: Bool
    public var gateOn: Bool
}

public struct LeaseResult: Equatable, Sendable {
    public var ok: Bool
    public var errorCode: GateErrorCode
    public var message: String
    public var leaseHeld: Bool
    public var leaseCount: Int
    public var gateOn: Bool
    public var gateOwned: Bool
    public var desired: Bool
    public var gateCleared: Bool
}

public struct ReconcileOutcome: Equatable, Sendable {
    public enum StateKind: String, Sendable {
        case owned
        case clean
        case corrupt
    }
    public var state: StateKind
    public var action: String?
    public var succeeded: Bool
    public var desired: Bool
}

public struct SignalOutcome: Equatable, Sendable {
    public var leaseCount: Int
    public var gateOwnedBefore: Bool
    public var gateOwnedAfter: Bool
    public var gateCleared: Bool
    public var desired: Bool
}

public final class LeaseLedger {
    public struct ConnectionState: Equatable, Sendable {
        public var held: Bool
        public var alive: Bool
        public var pid: Int32?
    }

    public let writer: GateWriting
    public let store: GateStore
    public let log: GateLog

    private let lock = NSRecursiveLock()
    private var connections: [Int: ConnectionState] = [:]
    public private(set) var leaseCount: Int = 0
    public private(set) var gateOwned: Bool = false
    public private(set) var desired: Bool = false
    /// 读 pmset 失败时的已知闸值兜底（启动对账/每次成功写入后更新）
    private var knownGateOn: Bool = false

    public init(writer: GateWriting, store: GateStore, log: GateLog) {
        self.writer = writer
        self.store = store
        self.log = log
    }

    // MARK: 连接表

    public func registerConnection(id: Int, pid: Int32? = nil) {
        lock.lock(); defer { lock.unlock() }
        connections[id] = ConnectionState(held: false, alive: true, pid: pid)
    }

    public func isAlive(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return connections[id]?.alive == true
    }

    public func isHeld(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return connections[id]?.held == true
    }

    public var connectionCount: Int {
        lock.lock(); defer { lock.unlock() }
        return connections.count
    }

    public var canIdleExit: Bool {
        lock.lock(); defer { lock.unlock() }
        return connections.isEmpty && leaseCount == 0 && !gateOwned
    }

    // MARK: 快照 / 读数

    /// 读实际闸（失败取已知值并更新已知值成功时）。
    private func readGateOnLocked() -> Bool {
        if let actual = writer.readDisabled() {
            knownGateOn = actual
            return actual
        }
        return knownGateOn
    }

    public func snapshot(for id: Int? = nil) -> LeaseSnapshot {
        lock.lock(); defer { lock.unlock() }
        let conn = id.flatMap { connections[$0] }
        return LeaseSnapshot(
            leaseHeld: conn?.held == true && conn?.alive == true,
            leaseCount: leaseCount,
            gateOwned: gateOwned,
            desired: desired,
            gateOn: readGateOnLocked()
        )
    }

    private func resultLocked(
        id: Int,
        ok: Bool,
        errorCode: GateErrorCode,
        message: String = "",
        leaseHeld: Bool? = nil,
        leaseCount: Int? = nil,
        gateOn: Bool? = nil,
        gateOwned: Bool? = nil,
        desired: Bool? = nil,
        gateCleared: Bool = false
    ) -> LeaseResult {
        let conn = connections[id]
        return LeaseResult(
            ok: ok,
            errorCode: errorCode,
            message: message,
            leaseHeld: leaseHeld ?? (conn?.held == true && conn?.alive == true),
            leaseCount: leaseCount ?? self.leaseCount,
            gateOn: gateOn ?? readGateOnLocked(),
            gateOwned: gateOwned ?? self.gateOwned,
            desired: desired ?? self.desired,
            gateCleared: gateCleared
        )
    }

    private func badRequestLocked(id: Int, message: String) -> LeaseResult {
        resultLocked(id: id, ok: false, errorCode: .badRequest, message: message, leaseHeld: false)
    }

    // MARK: 启动对账

    /// 启动对账（先于 listener）：owned/损坏 → pmset 0；desired 保留（损坏/缺失按 false）；缺失 → 新建 state。
    @discardableResult
    public func reconcile() -> ReconcileOutcome {
        lock.lock(); defer { lock.unlock() }
        switch store.loadState() {
        case .ok(let state, let legacy):
            gateOwned = state.gateOwned
            desired = state.desired
            if state.gateOwned {
                let off = writer.setDisabled(false)
                log.event("pmset-write", ("target", "0"), ("ok", Self.boolText(off)))
                if off {
                    gateOwned = false
                    knownGateOn = false
                    if !store.saveState(gateOwned: false, desired: desired) {
                        log.event("state-write-failed", ("op", "reconcile"), ("desired", "kept"))
                    }
                    log.event("reconcile", ("state", "owned"), ("action", "off"), ("result", "ok"), ("desired", "kept"))
                    return ReconcileOutcome(state: .owned, action: "off", succeeded: true, desired: desired)
                } else {
                    gateOwned = true
                    knownGateOn = writer.readDisabled() ?? true
                    _ = store.saveState(gateOwned: true, desired: desired)
                    log.event("reconcile", ("state", "owned"), ("action", "off"), ("result", "failed"), ("desired", "kept"))
                    log.event("reconcile-failed")
                    return ReconcileOutcome(state: .owned, action: "off", succeeded: false, desired: desired)
                }
            } else {
                if legacy {
                    // 旧格式缺 desired → 按 false 补写归一化
                    if !store.saveState(gateOwned: false, desired: false) {
                        log.event("state-write-failed", ("op", "reconcile-legacy"), ("desired", "kept"))
                    }
                }
                if let actual = writer.readDisabled() { knownGateOn = actual }
                log.event("reconcile", ("state", "clean"), ("action", "none"), ("result", "ok"), ("desired", "kept"))
                return ReconcileOutcome(state: .clean, action: nil, succeeded: true, desired: desired)
            }
        case .missing:
            gateOwned = false
            desired = false
            if !store.saveState(gateOwned: false, desired: false) {
                log.event("state-write-failed", ("op", "reconcile-missing"), ("desired", "kept"))
            }
            if let actual = writer.readDisabled() { knownGateOn = actual }
            log.event("reconcile", ("state", "clean"), ("action", "none"), ("result", "ok"), ("desired", "kept"))
            return ReconcileOutcome(state: .clean, action: nil, succeeded: true, desired: desired)
        case .corrupt:
            // 损坏：owned 按 true（撤闸）、desired 按 false（不自动恢复）安全方向
            gateOwned = true
            desired = false
            let off = writer.setDisabled(false)
            log.event("pmset-write", ("target", "0"), ("ok", Self.boolText(off)))
            if off {
                gateOwned = false
                knownGateOn = false
                _ = store.saveState(gateOwned: false, desired: false)
                log.event("reconcile", ("state", "corrupt"), ("action", "off"), ("result", "ok"), ("desired", "false"))
                return ReconcileOutcome(state: .corrupt, action: "off", succeeded: true, desired: false)
            } else {
                gateOwned = true
                knownGateOn = writer.readDisabled() ?? true
                _ = store.saveState(gateOwned: true, desired: false)
                log.event("reconcile", ("state", "corrupt"), ("action", "off"), ("result", "failed"), ("desired", "false"))
                log.event("reconcile-failed")
                return ReconcileOutcome(state: .corrupt, action: "off", succeeded: false, desired: false)
            }
        }
    }

    // MARK: state 操作

    public func state(for id: Int) -> LeaseResult {
        lock.lock(); defer { lock.unlock() }
        guard let conn = connections[id], conn.alive else {
            return badRequestLocked(id: id, message: "connection-not-alive")
        }
        return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: conn.held)
    }

    // MARK: hold

    public func hold(for id: Int, reason: String = "") -> LeaseResult {
        lock.lock(); defer { lock.unlock() }
        guard var conn = connections[id], conn.alive else {
            return badRequestLocked(id: id, message: "connection-not-alive")
        }
        let pid = conn.pid ?? 0

        // 本连接已持有：幂等（确保 state desired=true 落盘）
        if conn.held {
            guard store.saveState(gateOwned: true, desired: true) else {
                log.event("state-write-failed", ("op", "hold"), ("desired", Self.boolText(desired)))
                return resultLocked(id: id, ok: false, errorCode: .internalError, message: "state-write-failed")
            }
            gateOwned = true
            desired = true
            let gateOn = readGateOnLocked()
            logEvent("hold", [("pid", "\(pid)"), ("count", "\(leaseCount)"), ("already", "true"), ("desired", "true")], reason: reason)
            return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: true, leaseCount: leaseCount, gateOn: gateOn, gateOwned: true, desired: true)
        }

        if leaseCount == 0 {
            let prevOwned = gateOwned
            let prevDesired = desired
            // 写前日志：pmset 1 之前 state 必为 {gate_owned:true, desired:true}
            guard store.saveState(gateOwned: true, desired: true) else {
                log.event("state-write-failed", ("op", "hold"), ("desired", Self.boolText(prevDesired)))
                return resultLocked(id: id, ok: false, errorCode: .internalError, message: "state-write-failed", gateOwned: prevOwned, desired: prevDesired)
            }
            let on = writer.setDisabled(true)
            log.event("pmset-write", ("target", "1"), ("ok", Self.boolText(on)))
            if on {
                conn.held = true
                connections[id] = conn
                leaseCount = 1
                gateOwned = true
                desired = true
                knownGateOn = true
                logEvent("hold", [("pid", "\(pid)"), ("count", "1"), ("gate", "1"), ("desired", "true"), ("result", "ok")], reason: reason)
                return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: true, leaseCount: 1, gateOn: true, gateOwned: true, desired: true)
            } else {
                // 失败：state 回滚到调用前值；count 不变
                if !store.saveState(gateOwned: prevOwned, desired: prevDesired) {
                    log.event("state-write-failed", ("op", "hold-rollback"), ("desired", Self.boolText(prevDesired)))
                }
                gateOwned = prevOwned
                desired = prevDesired
                let gateOn = readGateOnLocked()
                logEvent("hold", [("pid", "\(pid)"), ("count", "\(leaseCount)"), ("gate", Self.gateText(gateOn)), ("desired", Self.boolText(prevDesired)), ("result", "failed")], reason: reason)
                return resultLocked(id: id, ok: false, errorCode: .gateWriteFailed, message: "pmset write failed", leaseHeld: false, leaseCount: leaseCount, gateOn: gateOn, gateOwned: prevOwned, desired: prevDesired)
            }
        } else {
            // 已有其他持有者：写 state desired=true，count+=1，不再写 pmset
            guard store.saveState(gateOwned: true, desired: true) else {
                log.event("state-write-failed", ("op", "hold"), ("desired", Self.boolText(desired)))
                return resultLocked(id: id, ok: false, errorCode: .internalError, message: "state-write-failed")
            }
            conn.held = true
            connections[id] = conn
            leaseCount += 1
            gateOwned = true
            desired = true
            let gateOn = readGateOnLocked()
            logEvent("hold", [("pid", "\(pid)"), ("count", "\(leaseCount)"), ("already", "true"), ("desired", "true")], reason: reason)
            return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: true, leaseCount: leaseCount, gateOn: gateOn, gateOwned: true, desired: true)
        }
    }

    // MARK: release

    public func release(for id: Int, reason: String = "") -> LeaseResult {
        lock.lock(); defer { lock.unlock() }
        guard var conn = connections[id], conn.alive else {
            return badRequestLocked(id: id, message: "connection-not-alive")
        }
        let pid = conn.pid ?? 0

        if conn.held && leaseCount > 1 {
            // 其他持有者仍在：只减自己的份额；desired 不动
            conn.held = false
            connections[id] = conn
            leaseCount -= 1
            let gateOn = readGateOnLocked()
            logEvent("release", [("pid", "\(pid)"), ("count", "\(leaseCount)"), ("gate", Self.gateText(gateOn)), ("desired", Self.boolText(desired)), ("result", "ok")], reason: reason)
            return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: false, leaseCount: leaseCount, gateOn: gateOn, gateCleared: false)
        }

        if conn.held && leaseCount == 1 {
            return clearForReleaseLocked(id: id, conn: &conn, pid: pid, sweep: false, reason: reason)
        }

        // 本连接未持有租约
        if leaseCount > 0 {
            let gateOn = readGateOnLocked()
            logEvent("release", [("pid", "\(pid)"), ("count", "\(leaseCount)"), ("gate", Self.gateText(gateOn)), ("desired", Self.boolText(desired)), ("result", "ok"), ("noop", "true")], reason: reason)
            return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: false, leaseCount: leaseCount, gateOn: gateOn, gateCleared: false)
        }

        // count == 0：release-sweep（确保关闭 + desired=false）
        return clearForReleaseLocked(id: id, conn: &conn, pid: pid, sweep: true, reason: reason)
    }

    /// count → 0 的关闭路径：写 {owned=true, desired=false} → pmset 0 → 清 owned。
    private func clearForReleaseLocked(id: Int, conn: inout ConnectionState, pid: Int32, sweep: Bool, reason: String) -> LeaseResult {
        // 写前日志：desired=false 必须在 pmset 0 之前落盘
        guard store.saveState(gateOwned: true, desired: false) else {
            log.event("state-write-failed", ("op", sweep ? "release-sweep" : "release"), ("desired", Self.boolText(desired)))
            return resultLocked(id: id, ok: false, errorCode: .internalError, message: "state-write-failed", gateCleared: false)
        }
        gateOwned = true
        let off = writer.setDisabled(false)
        log.event("pmset-write", ("target", "0"), ("ok", Self.boolText(off)))
        if off {
            knownGateOn = false
            gateOwned = false
            desired = false
            if !sweep {
                conn.held = false
                connections[id] = conn
                leaseCount = 0
            }
            if !store.saveState(gateOwned: false, desired: false) {
                log.event("state-write-failed", ("op", sweep ? "release-sweep-clear" : "release-clear"), ("desired", "false"))
            }
            if sweep {
                logEvent("release-sweep", [("count", "0"), ("gate", "0"), ("desired", "false")], reason: reason)
            } else {
                logEvent("release", [("pid", "\(pid)"), ("count", "0"), ("gate", "0"), ("desired", "false"), ("result", "ok")], reason: reason)
            }
            return resultLocked(id: id, ok: true, errorCode: .none, leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: false, gateCleared: true)
        } else {
            // pmset 0 失败：保留 owned=true 供重试/对账；desired 已 false；租约仍释放（count → 0）
            gateOwned = true
            desired = false
            knownGateOn = writer.readDisabled() ?? true
            if !sweep {
                conn.held = false
                connections[id] = conn
                leaseCount = 0
            }
            _ = store.saveState(gateOwned: true, desired: false)
            let gateOn = readGateOnLocked()
            if sweep {
                logEvent("release-sweep", [("count", "0"), ("gate", Self.gateText(gateOn)), ("desired", "false"), ("result", "failed")], reason: reason)
            } else {
                logEvent("release", [("pid", "\(pid)"), ("count", "0"), ("gate", Self.gateText(gateOn)), ("desired", "false"), ("result", "failed")], reason: reason)
            }
            return resultLocked(id: id, ok: false, errorCode: .gateClearFailed, message: "pmset clear failed", leaseHeld: false, leaseCount: 0, gateOn: gateOn, gateOwned: true, desired: false, gateCleared: false)
        }
    }

    // MARK: 断连

    /// 连接失效：若持有租约 → 等同 release（count 归零则撤闸），**desired 不动**；否则只删连接。
    @discardableResult
    public func disconnect(_ id: Int) -> LeaseResult? {
        lock.lock(); defer { lock.unlock() }
        guard let conn = connections.removeValue(forKey: id) else { return nil }
        let pid = conn.pid ?? 0
        guard conn.alive, conn.held else {
            return nil
        }
        if leaseCount > 1 {
            leaseCount -= 1
            let gateOn = readGateOnLocked()
            log.event("disconnect-release", ("pid", "\(pid)"), ("count", "\(leaseCount)"), ("gate", Self.gateText(gateOn)), ("desired", "kept"))
            return LeaseResult(ok: true, errorCode: .none, message: "", leaseHeld: false, leaseCount: leaseCount, gateOn: gateOn, gateOwned: gateOwned, desired: desired, gateCleared: false)
        }
        // count == 1 → 0：撤闸，desired 保留（自动恢复授权不清）
        let keptDesired = desired
        leaseCount = 0
        if !store.saveState(gateOwned: true, desired: keptDesired) {
            log.event("state-write-failed", ("op", "disconnect"), ("desired", "kept"))
        }
        gateOwned = true
        let off = writer.setDisabled(false)
        log.event("pmset-write", ("target", "0"), ("ok", Self.boolText(off)))
        if off {
            gateOwned = false
            desired = keptDesired
            knownGateOn = false
            if !store.saveState(gateOwned: false, desired: keptDesired) {
                log.event("state-write-failed", ("op", "disconnect-clear"), ("desired", "kept"))
            }
            log.event("disconnect-release", ("pid", "\(pid)"), ("count", "0"), ("gate", "0"), ("desired", "kept"))
            return LeaseResult(ok: true, errorCode: .none, message: "", leaseHeld: false, leaseCount: 0, gateOn: false, gateOwned: false, desired: keptDesired, gateCleared: true)
        } else {
            gateOwned = true
            desired = keptDesired
            knownGateOn = writer.readDisabled() ?? true
            _ = store.saveState(gateOwned: true, desired: keptDesired)
            let gateOn = readGateOnLocked()
            log.event("disconnect-release", ("pid", "\(pid)"), ("count", "0"), ("gate", Self.gateText(gateOn)), ("desired", "kept"), ("result", "failed"))
            return LeaseResult(ok: false, errorCode: .gateClearFailed, message: "pmset clear failed", leaseHeld: false, leaseCount: 0, gateOn: gateOn, gateOwned: true, desired: keptDesired, gateCleared: false)
        }
    }

    public func forceRemoveConnection(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        if let conn = connections[id], conn.held { leaseCount = max(0, leaseCount - 1) }
        connections.removeValue(forKey: id)
    }

    // MARK: SIGTERM / SIGINT

    /// 信号退出：若持有租约或 state owned → pmset 0 并清 owned（失败保留 owned）；desired 保留。
    @discardableResult
    public func shutdownForSignal() -> SignalOutcome {
        lock.lock(); defer { lock.unlock() }
        let hadLeases = leaseCount
        let ownedBefore = gateOwned
        let keptDesired = desired
        if leaseCount > 0 || gateOwned {
            if !store.saveState(gateOwned: true, desired: keptDesired) {
                log.event("state-write-failed", ("op", "sigterm"), ("desired", "kept"))
            }
            let off = writer.setDisabled(false)
            log.event("pmset-write", ("target", "0"), ("ok", Self.boolText(off)))
            leaseCount = 0
            for key in connections.keys { connections[key]?.held = false }
            if off {
                gateOwned = false
                knownGateOn = false
                desired = keptDesired
                _ = store.saveState(gateOwned: false, desired: keptDesired)
                log.event("sigterm", ("count", "\(hadLeases)"), ("owned", Self.boolText(ownedBefore)), ("gate", "0"), ("desired", "kept"))
                return SignalOutcome(leaseCount: hadLeases, gateOwnedBefore: ownedBefore, gateOwnedAfter: false, gateCleared: true, desired: keptDesired)
            } else {
                gateOwned = true
                desired = keptDesired
                knownGateOn = writer.readDisabled() ?? true
                _ = store.saveState(gateOwned: true, desired: keptDesired)
                log.event("sigterm", ("count", "\(hadLeases)"), ("owned", "true"), ("gate", "1"), ("desired", "kept"), ("result", "failed"))
                return SignalOutcome(leaseCount: hadLeases, gateOwnedBefore: ownedBefore, gateOwnedAfter: true, gateCleared: false, desired: keptDesired)
            }
        }
        log.event("sigterm", ("count", "0"), ("owned", Self.boolText(ownedBefore)), ("gate", Self.gateText(readGateOnLocked())), ("desired", "kept"))
        return SignalOutcome(leaseCount: 0, gateOwnedBefore: ownedBefore, gateOwnedAfter: gateOwned, gateCleared: false, desired: keptDesired)
    }

    /// 写事件并在尾部追加 `reason=...`（仅当日志用途；空则不写）。
    private func logEvent(_ name: String, _ fields: [(String, String)], reason: String) {
        var all = fields
        if !reason.isEmpty { all.append(("reason", reason)) }
        log.event(name, fields: all)
    }

    private static func boolText(_ value: Bool) -> String { value ? "true" : "false" }
    private static func gateText(_ value: Bool) -> String { value ? "1" : "0" }
}
