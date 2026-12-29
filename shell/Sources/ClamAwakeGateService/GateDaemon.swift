// ClamAwake 开关免密 B — gate.log 日志、请求处理器与 NSXPC 守护进程
// GPL-3.0，见仓库 LICENSE
//
// 全部请求、断连事件、信号、空闲定时器串行到同一 DispatchQueue。
// 连接校验：listener 级 setConnectionCodeSigningRequirement（identifier+cdhash）+
// delegate 内 SecCodeCopyGuestWithAttributes/SecCodeCheckValidity 同等校验兜底；
// delegate 再查 effectiveUserIdentifier != 0 与连接数上限（16）。
// 生产 main 只用固定配置（GatePaths），不读任何环境变量；TestHost 用显式命令行参数。

import Foundation
import ClamAwakeGateCore
import Darwin
import Security

// MARK: - 日志

/// gate.log：ISO8601 前缀 + 单行 key=value，追加；权限 644（生产 root:wheel）。
public final class GateLog {
    public let path: String
    public let enforceOwnership: Bool
    private let now: () -> Date
    private let lock = NSLock()

    public init(path: String, enforceOwnership: Bool = false, now: @escaping () -> Date = Date.init) {
        self.path = path
        self.enforceOwnership = enforceOwnership
        self.now = now
    }

    /// 写一行事件：`<ISO8601> <name> key=value ...`；所有值做单行转义。
    public func event(_ name: String, _ fields: (String, String)...) {
        event(name, fields: fields)
    }

    /// 数组版（便于按需追加 reason 字段）。
    public func event(_ name: String, fields: [(String, String)]) {
        var parts: [String] = [Self.sanitizeToken(name)]
        for (key, value) in fields {
            parts.append("\(Self.sanitizeToken(key))=\(Self.sanitizeValue(value))")
        }
        let line = Self.timestamp(now()) + " " + parts.joined(separator: " ") + "\n"
        append(line)
    }

    /// 写一行模板事件 `name token`（无 key=value；用于 `self-check ok`）。
    public func status(_ name: String, _ token: String) {
        let line = Self.timestamp(now()) + " " + Self.sanitizeToken(name) + " " + Self.sanitizeToken(token) + "\n"
        append(line)
    }

    public static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func sanitizeValue(_ value: String, maxLength: Int = 200) -> String {
        var out = ""
        out.reserveCapacity(min(value.count, maxLength))
        for character in value {
            if isUnsafe(character) {
                out.append("_")
            } else {
                out.append(character)
            }
        }
        if out.count > maxLength { out = String(out.prefix(maxLength)) }
        return out
    }

    public static func sanitizeToken(_ token: String) -> String {
        var out = ""
        for character in token {
            if isUnsafe(character) {
                out.append("_")
            } else {
                out.append(character)
            }
        }
        return out.isEmpty ? "_" : out
    }

    private static func isUnsafe(_ character: Character) -> Bool {
        if character == " " || character == "\t" || character == "\n" || character == "\r" { return true }
        for scalar in character.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7f {
            return true
        }
        return false
    }

    private func append(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        let fileManager = FileManager.default
        let directory = (path as NSString).deletingLastPathComponent
        if !fileManager.fileExists(atPath: directory) {
            try? fileManager.createDirectory(
                atPath: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: GatePaths.logDirectoryPermissions]
            )
        }
        if !fileManager.fileExists(atPath: path) {
            fileManager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: GatePaths.filePermissions])
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
        if enforceOwnership {
            _ = chmod(path, mode_t(GatePaths.filePermissions))
            _ = chown(path, 0, 0)
            _ = chmod(directory, mode_t(GatePaths.logDirectoryPermissions))
            _ = chown(directory, 0, 0)
        }
    }
}

// MARK: - 请求处理器（协议 → 账本 → 回复；可脱离 XPC 单测）

public final class GateRequestProcessor {
    public let ledger: LeaseLedger
    public let protocolVersion: Int
    public let serviceVersion: String

    public init(
        ledger: LeaseLedger,
        protocolVersion: Int = GateProtocol.version,
        serviceVersion: String = GateProtocol.serviceVersion
    ) {
        self.ledger = ledger
        self.protocolVersion = protocolVersion
        self.serviceVersion = serviceVersion
    }

    public func process(_ data: Data, connectionID: Int) -> Data {
        switch GateWire.validateRequest(data, expectedProtocolVersion: protocolVersion) {
        case .valid(let request):
            let result: LeaseResult
            switch request.op {
            case .state: result = ledger.state(for: connectionID)
            case .hold: result = ledger.hold(for: connectionID, reason: request.reason)
            case .release: result = ledger.release(for: connectionID, reason: request.reason)
            }
            let reply = GateReply(
                protocolVersion: protocolVersion,
                serviceVersion: serviceVersion,
                ok: result.ok,
                errorCode: result.errorCode.rawValue,
                message: result.message,
                leaseHeld: result.leaseHeld,
                leaseCount: result.leaseCount,
                gateOn: result.gateOn,
                gateOwned: result.gateOwned,
                desired: result.desired,
                gateCleared: result.gateCleared
            )
            return GateWire.encodeReply(reply)
        case .badRequest(let reason):
            ledger.log.event("bad-request", ("reason", reason), ("size", "\(data.count)"))
            return rejectionReply(code: .badRequest, message: reason)
        case .unsupportedProtocol(let clientVersion):
            ledger.log.event("unsupported-protocol", ("client", "\(clientVersion)"), ("daemon", "\(protocolVersion)"))
            return rejectionReply(code: .unsupportedProtocol, message: "protocol version \(protocolVersion)")
        }
    }

    public func rejectionReply(code: GateErrorCode, message: String) -> Data {
        let snapshot = ledger.snapshot()
        let reply = GateReply(
            protocolVersion: protocolVersion,
            serviceVersion: serviceVersion,
            ok: false,
            errorCode: code.rawValue,
            message: message,
            leaseHeld: false,
            leaseCount: snapshot.leaseCount,
            gateOn: snapshot.gateOn,
            gateOwned: snapshot.gateOwned,
            desired: snapshot.desired,
            gateCleared: false
        )
        return GateWire.encodeReply(reply)
    }
}

// MARK: - 守护进程配置

public struct GateDaemonConfiguration {
    public var machServiceName: String
    public var pinPath: String
    public var statePath: String
    public var supportDirectory: String
    public var logPath: String
    public var enforceOwnership: Bool
    public var protocolVersion: Int
    public var serviceVersion: String
    public var idleExitSeconds: TimeInterval
    public var maxConnections: Int
    public var gateWriter: GateWriting
    /// 自身 CDHash 候选（生产：Security + codesign；测试可注入）
    public var selfCDHashProvider: () -> [String]
    /// 期望的 daemon CDHash（nil = 用 pin.daemon_cdhash；TestHost 可注入）
    public var expectedDaemonCDHash: String?
    /// delegate 内再做一次 SecCode 校验（与 listener 级 requirement 双重防线）
    public var delegateRequirementCheck: Bool
    public var onExit: (Int32) -> Void
    public var now: () -> Date

    public init(
        machServiceName: String,
        pinPath: String,
        statePath: String,
        supportDirectory: String? = nil,
        logPath: String,
        enforceOwnership: Bool = false,
        protocolVersion: Int = GateProtocol.version,
        serviceVersion: String = GateProtocol.serviceVersion,
        idleExitSeconds: TimeInterval = GateProtocol.idleExitSeconds,
        maxConnections: Int = GateProtocol.maxConnections,
        gateWriter: GateWriting = PMSetRunner(),
        selfCDHashProvider: @escaping () -> [String] = { SelfCDHash.availableHashes() },
        expectedDaemonCDHash: String? = nil,
        delegateRequirementCheck: Bool = true,
        onExit: @escaping (Int32) -> Void = { exit($0) },
        now: @escaping () -> Date = Date.init
    ) {
        self.machServiceName = machServiceName
        self.pinPath = pinPath
        self.statePath = statePath
        if let supportDirectory {
            self.supportDirectory = supportDirectory
        } else {
            self.supportDirectory = (statePath as NSString).deletingLastPathComponent
        }
        self.logPath = logPath
        self.enforceOwnership = enforceOwnership
        self.protocolVersion = protocolVersion
        self.serviceVersion = serviceVersion
        self.idleExitSeconds = idleExitSeconds
        self.maxConnections = maxConnections
        self.gateWriter = gateWriter
        self.selfCDHashProvider = selfCDHashProvider
        self.expectedDaemonCDHash = expectedDaemonCDHash
        self.delegateRequirementCheck = delegateRequirementCheck
        self.onExit = onExit
        self.now = now
    }

    /// 生产配置：固定路径、root 属主、真实 pmset、真实自检；不读取任何环境变量。
    public static func production() -> GateDaemonConfiguration {
        GateDaemonConfiguration(
            machServiceName: GatePaths.machServiceName,
            pinPath: GatePaths.pinPath,
            statePath: GatePaths.statePath,
            supportDirectory: GatePaths.supportDirectory,
            logPath: GatePaths.gateLogPath,
            enforceOwnership: true,
            protocolVersion: GateProtocol.version,
            serviceVersion: GateProtocol.serviceVersion,
            idleExitSeconds: GateProtocol.idleExitSeconds,
            maxConnections: GateProtocol.maxConnections,
            gateWriter: PMSetRunner(),
            selfCDHashProvider: { SelfCDHash.availableHashes() },
            expectedDaemonCDHash: nil,
            delegateRequirementCheck: true,
            onExit: { exit($0) },
            now: Date.init
        )
    }
}

// MARK: - NSXPC 守护进程

final class GateXPCHandler: NSObject, ClamAwakeGateXPC {
    weak var daemon: GateDaemon?
    let connectionID: Int

    init(daemon: GateDaemon, connectionID: Int) {
        self.daemon = daemon
        self.connectionID = connectionID
    }

    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
        guard let daemon else { return }
        daemon.handleRequest(request, connectionID: connectionID, reply: reply)
    }
}

public final class GateDaemon: NSObject, NSXPCListenerDelegate {
    private struct ConnectionBox {
        let id: Int
        let pid: Int32
    }

    public let configuration: GateDaemonConfiguration
    public let log: GateLog
    public let store: GateStore
    public let ledger: LeaseLedger
    public let processor: GateRequestProcessor

    private let queue: DispatchQueue
    private var listener: NSXPCListener?
    private var connections: [ObjectIdentifier: ConnectionBox] = [:]
    private var nextConnectionID: Int = 1
    private var clientRequirement: String?
    private var idleGeneration: Int = 0
    private var idleScheduled: Bool = false
    private var signalSources: [DispatchSourceSignal] = []
    private var started: Bool = false
    private var exiting: Bool = false

    public init(configuration: GateDaemonConfiguration) {
        self.configuration = configuration
        self.queue = DispatchQueue(label: "com.clamawake.gate.serial")
        self.log = GateLog(path: configuration.logPath, enforceOwnership: configuration.enforceOwnership, now: configuration.now)
        let storeConfiguration = GateStoreConfiguration(
            pinPath: configuration.pinPath,
            statePath: configuration.statePath,
            supportDirectory: configuration.supportDirectory,
            enforceOwnership: configuration.enforceOwnership
        )
        let store = GateStore(configuration: storeConfiguration, now: configuration.now)
        self.store = store
        let ledger = LeaseLedger(writer: configuration.gateWriter, store: store, log: self.log)
        self.ledger = ledger
        self.processor = GateRequestProcessor(
            ledger: ledger,
            protocolVersion: configuration.protocolVersion,
            serviceVersion: configuration.serviceVersion
        )
        super.init()
    }

    // MARK: 启动

    /// 启动对账 → pin 校验 → 自身 CDHash 自检 → 安装信号处理 → 起 listener → 空闲定时。
    /// 校验失败：记日志并 exit 0（不进入 launchd 重启循环）。
    @discardableResult
    public func start() -> Bool {
        let precheck = queue.sync { started || exiting }
        if precheck { return false }
        log.event("start", ("version", configuration.serviceVersion), ("protocol", "\(configuration.protocolVersion)"))

        // 1) 启动对账（先于 listener；安全态优先，即使随后 pin/自检失败也已撤闸）
        let ready: Bool = queue.sync {
            _ = ledger.reconcile()
            switch store.loadPin() {
            case .ok(let pin):
                clientRequirement = pin.clientRequirement
                let expected = configuration.expectedDaemonCDHash ?? pin.daemonCDHash
                let candidates = configuration.selfCDHashProvider()
                if !SelfCheck.passes(expected: expected, candidates: candidates) {
                    log.event("self-check-failed", ("expected", expected), ("actual", candidates.first ?? "none"))
                    return false
                }
                log.status("self-check", "ok")
                return true
            case .missing:
                log.event("pin-invalid", ("reason", "missing"))
                return false
            case .invalid(let reason):
                log.event("pin-invalid", ("reason", reason))
                return false
            }
        }
        guard ready else {
            queue.sync { exitProcessLocked(0) }
            return false
        }

        installSignalHandlers()

        let listener = NSXPCListener(machServiceName: configuration.machServiceName)
        listener.delegate = self
        if let requirement = queue.sync(execute: { clientRequirement }) {
            listener.setConnectionCodeSigningRequirement(requirement)
        }
        queue.sync {
            self.listener = listener
            self.started = true
        }
        listener.resume()
        queue.sync { scheduleIdleIfNeededLocked() }
        return true
    }

    public func stop() {
        queue.sync {
            exiting = true
            cancelIdleLocked()
            listener?.invalidate()
            listener = nil
            for source in signalSources { source.cancel() }
            signalSources.removeAll()
            connections.removeAll()
        }
    }

    // MARK: 连接接受 / 断连

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let pid = connection.processIdentifier
        let uid = connection.effectiveUserIdentifier
        if uid == 0 {
            log.event("client-rejected", ("pid", "\(pid)"), ("reason", "uid"))
            return false
        }
        let snapshot = queue.sync { (clientRequirement, exiting) }
        guard let requirement = snapshot.0, !snapshot.1 else {
            log.event("client-rejected", ("pid", "\(pid)"), ("reason", "limit"))
            return false
        }
        if configuration.delegateRequirementCheck {
            if !GateCodeCheck.checkProcess(pid: pid, requirementText: requirement) {
                log.event("client-rejected", ("pid", "\(pid)"), ("reason", "requirement"))
                return false
            }
        }
        let key = ObjectIdentifier(connection)
        let acceptedID: Int? = queue.sync {
            if exiting || connections.count >= configuration.maxConnections { return nil }
            let id = nextConnectionID
            nextConnectionID += 1
            connections[key] = ConnectionBox(id: id, pid: pid)
            ledger.registerConnection(id: id, pid: pid)
            cancelIdleLocked()
            return id
        }
        guard let connectionID = acceptedID else {
            log.event("client-rejected", ("pid", "\(pid)"), ("reason", "limit"))
            return false
        }
        let handler = GateXPCHandler(daemon: self, connectionID: connectionID)
        connection.exportedInterface = NSXPCInterface(with: ClamAwakeGateXPC.self)
        connection.exportedObject = handler
        connection.invalidationHandler = { [weak self] in
            self?.queue.async { self?.handleInvalidation(key: key) }
        }
        connection.resume()
        log.event("client-accepted", ("pid", "\(pid)"))
        return true
    }

    private func handleInvalidation(key: ObjectIdentifier) {
        guard !exiting else { return }
        guard let box = connections.removeValue(forKey: key) else { return }
        ledger.disconnect(box.id)
        scheduleIdleIfNeededLocked()
    }

    // MARK: 请求

    func handleRequest(_ data: Data, connectionID: Int, reply: @escaping @Sendable (Data) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.exiting {
                reply(self.processor.rejectionReply(code: .badRequest, message: "shutting-down"))
                return
            }
            reply(self.processor.process(data, connectionID: connectionID))
        }
    }

    // MARK: 空闲退出

    private func cancelIdleLocked() {
        idleGeneration += 1
        idleScheduled = false
    }

    private func scheduleIdleIfNeededLocked() {
        guard started, !exiting, !idleScheduled else { return }
        guard connections.isEmpty, ledger.canIdleExit else { return }
        idleScheduled = true
        idleGeneration += 1
        let generation = idleGeneration
        let delay = max(0.01, configuration.idleExitSeconds)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            guard generation == self.idleGeneration, self.idleScheduled, !self.exiting else { return }
            self.idleScheduled = false
            guard self.connections.isEmpty, self.ledger.canIdleExit else { return }
            self.log.event("idle-exit")
            self.exitProcessLocked(0)
        }
    }

    // MARK: 信号

    private func installSignalHandlers() {
        queue.sync {
            guard signalSources.isEmpty else { return }
            for sig in [SIGTERM, SIGINT] {
                signal(sig, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
                source.setEventHandler { [weak self] in self?.handleSignal(sig) }
                source.resume()
                signalSources.append(source)
            }
        }
    }

    private func handleSignal(_ sig: Int32) {
        guard !exiting else { return }
        _ = ledger.shutdownForSignal()
        exitProcessLocked(0)
    }

    private func exitProcessLocked(_ code: Int32) {
        guard !exiting else { return }
        exiting = true
        cancelIdleLocked()
        listener?.invalidate()
        listener = nil
        for source in signalSources { source.cancel() }
        signalSources.removeAll()
        connections.removeAll()
        configuration.onExit(code)
    }
}
