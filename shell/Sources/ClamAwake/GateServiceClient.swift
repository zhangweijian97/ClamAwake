// ClamAwake 开关免密 B — 掌闸服务 XPC 客户端（App 侧）
// GPL-3.0，见仓库 LICENSE
//
// 读 pin（生产固定路径；测试实例经 TestEnvironment 覆盖）→ 构造 daemon requirement →
// NSXPCConnection(.privileged) → probe / state / hold / release。
// 持有期维持一条租约连接（连接不主动关）；连接失效由 invalidation 维护 leaseHeld 并通知控制器。
// 超时：探测 0.5s；state 1s；hold/release 3s。

import Foundation
import ClamAwakeGateCore

// MARK: - pin 与客户端配置

struct GatePin: Codable, Equatable {
    var protocolVersion: Int
    var clientIdentifier: String
    var clientCDHash: String
    var clientPath: String?
    var clientVersion: String?
    var daemonIdentifier: String
    var daemonCDHash: String
    var daemonVersion: String?
    var installedAt: String?
    var installID: String?
    var installMode: String?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case clientIdentifier = "client_identifier"
        case clientCDHash = "client_cdhash"
        case clientPath = "client_path"
        case clientVersion = "client_version"
        case daemonIdentifier = "daemon_identifier"
        case daemonCDHash = "daemon_cdhash"
        case daemonVersion = "daemon_version"
        case installedAt = "installed_at"
        case installID = "install_id"
        case installMode = "install_mode"
    }
}

enum GatePinLoad {
    case ok(GatePin)
    case missing
    case invalid(String)
}

struct GateClientConfiguration: Equatable {
    var serviceName: String
    var pinPath: String

    /// 生产配置；测试实例的 service/pin 覆盖只经 TestEnvironment（生产 bundle id 下全部忽略）。
    static func production() -> GateClientConfiguration {
        GateClientConfiguration(
            serviceName: TestEnvironment.gateServiceName ?? GateProtocol.machService,
            pinPath: TestEnvironment.gatePinPath ?? GatePaths.pinPath
        )
    }
}

/// 控制器依赖的客户端接口（单测注入 fake；真实实现为 GateServiceClient）。
protocol GateServicing: AnyObject {
    var leaseHeld: Bool { get }
    var onLeaseLost: (() -> Void)? { get set }
    func probe() -> GateServiceState
    func readState() -> GateReply?
    func hold(reason: String, completion: @escaping (GateReply?) -> Void)
    func release(reason: String, completion: @escaping (GateReply?) -> Void)
    func invalidateLease()
}

// MARK: - 同步/异步回执盒（保证只回调一次；超时不挂死）

private final class GateSyncBox: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var data: Data?
    private var finished = false

    func finish(_ value: Data?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        data = value
        lock.unlock()
        semaphore.signal()
    }

    func wait(timeout: TimeInterval) -> Data? {
        let result = semaphore.wait(timeout: .now() + timeout)
        if result == .timedOut { return nil }
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

private final class GateAsyncBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let completion: (Data?) -> Void

    init(completion: @escaping (Data?) -> Void) {
        self.completion = completion
    }

    func finish(_ value: Data?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        lock.unlock()
        DispatchQueue.main.async { [completion] in completion(value) }
    }
}

// MARK: - 客户端实现

final class GateServiceClient: GateServicing {
    let configuration: GateClientConfiguration

    private let lock = NSLock()
    private var leaseConnection: NSXPCConnection?
    private var leaseHeldFlag = false
    private var desiredValue: Bool?

    /// 租约连接被服务端/内核断开（非本客户端主动 invalidate）时回调（主线程）。
    var onLeaseLost: (() -> Void)?

    init(configuration: GateClientConfiguration = .production()) {
        self.configuration = configuration
    }

    var leaseHeld: Bool {
        lock.lock(); defer { lock.unlock() }
        return leaseHeldFlag
    }

    /// 最近一次回复里的 daemon desired（供诊断/测试）。
    var daemonDesired: Bool? {
        lock.lock(); defer { lock.unlock() }
        return desiredValue
    }

    // MARK: pin

    func loadPin() -> GatePinLoad {
        let path = configuration.pinPath
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let pin = try PropertyListDecoder().decode(GatePin.self, from: data)
            guard GateRequirement.isValidIdentifier(pin.daemonIdentifier) else { return .invalid("daemon-identifier") }
            guard GateRequirement.isValidCDHash(pin.daemonCDHash) else { return .invalid("daemon-cdhash") }
            return .ok(pin)
        } catch {
            return .invalid("decode")
        }
    }

    // MARK: 连接

    private func makeConnection(requirement: String) -> NSXPCConnection {
        // 生产：root LaunchDaemon 在 system 域，需要 .privileged。
        // 测试实例（统一双门禁 + 显式服务名覆盖）：测试 host 跑在 gui 域 LaunchAgent；
        // NSXPCConnection(.privileged) 只查 system bootstrap 域（实测 lookup error 3），
        // 故测试服务名覆盖时用用户域连接（listener 的验签 requirement 照常生效）。
        let options: NSXPCConnection.Options = TestEnvironment.gateServiceName == nil ? [.privileged] : []
        let connection = NSXPCConnection(machServiceName: configuration.serviceName, options: options)
        connection.remoteObjectInterface = NSXPCInterface(with: ClamAwakeGateXPC.self)
        connection.setCodeSigningRequirement(requirement)
        connection.activate()
        return connection
    }

    private func makeConnectionFromPin() -> NSXPCConnection? {
        guard case .ok(let pin) = loadPin() else { return nil }
        guard pin.protocolVersion == GateProtocol.version else { return nil }
        guard let requirement = try? GateRequirement.daemonRequirement(
            identifier: pin.daemonIdentifier, cdhash: pin.daemonCDHash) else { return nil }
        return makeConnection(requirement: requirement)
    }

    private func ensureLeaseConnection() -> NSXPCConnection? {
        lock.lock()
        if let existing = leaseConnection { lock.unlock(); return existing }
        lock.unlock()
        guard let connection = makeConnectionFromPin() else { return nil }
        let handleLoss = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.leaseConnectionInvalidated(connection)
        }
        // 远端 daemon 被杀/崩溃：NSXPC 可能先发 interruption（launchd 立即拉起新实例时尤其如此），
        // 再发 invalidation；两者都视为租约失效（连接已断=租约已灭），交由控制器重连/回滚。
        connection.invalidationHandler = handleLoss
        connection.interruptionHandler = handleLoss
        lock.lock()
        if let existing = leaseConnection {
            lock.unlock()
            connection.invalidate()
            return existing
        }
        leaseConnection = connection
        lock.unlock()
        return connection
    }

    private func leaseConnectionInvalidated(_ connection: NSXPCConnection) {
        lock.lock()
        guard leaseConnection === connection else { lock.unlock(); return }
        leaseConnection = nil
        let wasHeld = leaseHeldFlag
        leaseHeldFlag = false
        lock.unlock()
        if wasHeld {
            DispatchQueue.main.async { [weak self] in self?.onLeaseLost?() }
        }
    }

    /// 丢弃当前租约连接（先清本地引用再 invalidate：不触发 onLeaseLost）。
    private func dropLeaseConnection() {
        lock.lock()
        let connection = leaseConnection
        leaseConnection = nil
        leaseHeldFlag = false
        lock.unlock()
        connection?.invalidate()
    }

    private func updateLease(held: Bool, desired: Bool?) {
        lock.lock()
        leaseHeldFlag = held
        if let desired { desiredValue = desired }
        lock.unlock()
    }

    private func sendSync(connection: NSXPCConnection, request: GateRequest, timeout: TimeInterval) -> Data? {
        let box = GateSyncBox()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in box.finish(nil) }) as? ClamAwakeGateXPC else {
            return nil
        }
        proxy.perform(GateWire.encodeRequest(request)) { data in box.finish(data) }
        return box.wait(timeout: timeout)
    }

    private func sendAsync(connection: NSXPCConnection, request: GateRequest, timeout: TimeInterval,
                           completion: @escaping (Data?) -> Void) {
        let box = GateAsyncBox(completion: completion)
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in box.finish(nil) }) as? ClamAwakeGateXPC else {
            box.finish(nil)
            return
        }
        proxy.perform(GateWire.encodeRequest(request)) { data in box.finish(data) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { box.finish(nil) }
    }

    private func isMismatch(_ reply: GateReply) -> Bool {
        reply.protocolVersion != GateProtocol.version
            || reply.errorCode == GateErrorCode.unsupportedProtocol.rawValue
    }

    // MARK: 探测 / state

    /// 探测重试（评审 M-3 / 设计 R14）：daemon 空闲退出后首次冷启动可能超过单拍 0.5s；
    /// 仅对 `.unavailable` 做一次短重试（中间短暂等待），其它状态（notInstalled/mismatch/ready）不重试。
    /// 总延迟上界 ≈ 0.5s + 0.15s + 0.5s ≈ 1.15s，保持入口可接受。
    static func probeWithRetry(retryDelay: TimeInterval = 0.15, _ attempt: () -> GateServiceState) -> GateServiceState {
        let first = attempt()
        guard first == .unavailable else { return first }
        if retryDelay > 0 { Thread.sleep(forTimeInterval: retryDelay) }
        return attempt()
    }

    /// 同步探测（单拍 ≤0.5s；unavailable 时短重试一次，总 ≤ ~1.15s）：
    /// pin 缺失 → notInstalled；协议不等 → mismatch；ok → ready；否则 unavailable。
    /// 探测连接用完即 invalidate（不持租约）。
    func probe() -> GateServiceState {
        Self.probeWithRetry { self.probeOnce() }
    }

    private func probeOnce() -> GateServiceState {
        switch loadPin() {
        case .missing:
            return .notInstalled
        case .invalid:
            return .unavailable
        case .ok(let pin):
            if pin.protocolVersion != GateProtocol.version { return .mismatch }
            guard let requirement = try? GateRequirement.daemonRequirement(
                identifier: pin.daemonIdentifier, cdhash: pin.daemonCDHash) else { return .unavailable }
            let connection = makeConnection(requirement: requirement)
            defer { connection.invalidate() }
            guard let data = sendSync(connection: connection,
                                      request: GateRequest(op: .state, reason: "probe"),
                                      timeout: 0.5),
                  let reply = try? GateWire.decodeReply(data) else {
                return .unavailable
            }
            if isMismatch(reply) { return .mismatch }
            return reply.ok ? .ready : .unavailable
        }
    }

    /// 现读 daemon state（≤1s）；失败返回 nil（调用方按 desired 未知 fail-closed）。
    func readState() -> GateReply? {
        guard let connection = makeConnectionFromPin() else { return nil }
        defer { connection.invalidate() }
        guard let data = sendSync(connection: connection,
                                  request: GateRequest(op: .state, reason: "state"),
                                  timeout: 1.0),
              let reply = try? GateWire.decodeReply(data),
              reply.ok, !isMismatch(reply) else {
            return nil
        }
        lock.lock()
        desiredValue = reply.desired
        lock.unlock()
        return reply
    }

    // MARK: hold / release

    func hold(reason: String, completion: @escaping (GateReply?) -> Void) {
        guard let connection = ensureLeaseConnection() else { completion(nil); return }
        let request = GateRequest(op: .hold, reason: reason)
        sendAsync(connection: connection, request: request, timeout: 3.0) { [weak self] data in
            guard let self else { completion(nil); return }
            guard let data, let reply = try? GateWire.decodeReply(data) else {
                // 超时/失效：丢弃连接（daemon 断连即释放，避免迟到 hold 残留）
                self.dropLeaseConnection()
                completion(nil)
                return
            }
            if self.isMismatch(reply) {
                self.updateLease(held: false, desired: reply.desired)
                self.dropLeaseConnection()
                completion(reply)
                return
            }
            self.updateLease(held: reply.ok && reply.leaseHeld, desired: reply.desired)
            if !reply.ok {
                self.dropLeaseConnection()
            }
            completion(reply)
        }
    }

    func release(reason: String, completion: @escaping (GateReply?) -> Void) {
        let leaseConnection: NSXPCConnection?
        lock.lock()
        leaseConnection = self.leaseConnection
        lock.unlock()

        let connection: NSXPCConnection
        let isLeaseConnection: Bool
        if let leaseConnection {
            connection = leaseConnection
            isLeaseConnection = true
        } else {
            guard let temporary = makeConnectionFromPin() else { completion(nil); return }
            connection = temporary
            isLeaseConnection = false
        }

        let request = GateRequest(op: .release, reason: reason)
        sendAsync(connection: connection, request: request, timeout: 3.0) { [weak self] data in
            guard let self else {
                if !isLeaseConnection { connection.invalidate() }
                completion(nil)
                return
            }
            guard let data, let reply = try? GateWire.decodeReply(data) else {
                if isLeaseConnection { self.dropLeaseConnection() } else { connection.invalidate() }
                completion(nil)
                return
            }
            if self.isMismatch(reply) {
                self.updateLease(held: false, desired: reply.desired)
                if isLeaseConnection { self.dropLeaseConnection() } else { connection.invalidate() }
                completion(reply)
                return
            }
            self.updateLease(held: reply.ok && reply.leaseHeld, desired: reply.desired)
            if isLeaseConnection {
                // 已不再持有该连接租约（成功/失败/他处仍持）→ 收掉这条连接
                if !reply.ok || !reply.leaseHeld { self.dropLeaseConnection() }
            } else {
                connection.invalidate()
            }
            completion(reply)
        }
    }

    /// 立即丢弃租约连接（quit 失败/超时兜底：daemon 断连即释放）。
    func invalidateLease() {
        dropLeaseConnection()
    }
}
