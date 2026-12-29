// ClamAwake 开关免密 B — pin/state 模型、原子读写、自身 CDHash 自检
// GPL-3.0，见仓库 LICENSE
//
// pin.plist：安装/重钉时由 root 事务写，daemon 读它得到 client/daemon 的 identifier+CDHash。
// state.plist：{gate_owned, desired, updated_at}。写前日志不变量：
//   · pmset 1 之前 state 必为 {gate_owned:true, desired:true}
//   · pmset 0 之前 desired=false 已落盘；成功后才清 gate_owned=false
// 损坏 → gate_owned 按 true（安全方向撤闸）、desired 按 false（不自动恢复）。

import Foundation
import ClamAwakeGateCore
import Darwin
import Security

// MARK: - Pin

public struct Pin: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var clientIdentifier: String
    public var clientCDHash: String
    public var clientPath: String?
    public var clientVersion: String?
    public var daemonIdentifier: String
    public var daemonCDHash: String
    public var daemonVersion: String?
    public var installedAt: String?
    public var installID: String?
    public var installMode: String?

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

    public init(
        protocolVersion: Int = GateProtocol.version,
        clientIdentifier: String,
        clientCDHash: String,
        clientPath: String? = nil,
        clientVersion: String? = nil,
        daemonIdentifier: String,
        daemonCDHash: String,
        daemonVersion: String? = nil,
        installedAt: String? = nil,
        installID: String? = nil,
        installMode: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.clientIdentifier = clientIdentifier
        self.clientCDHash = clientCDHash
        self.clientPath = clientPath
        self.clientVersion = clientVersion
        self.daemonIdentifier = daemonIdentifier
        self.daemonCDHash = daemonCDHash
        self.daemonVersion = daemonVersion
        self.installedAt = installedAt
        self.installID = installID
        self.installMode = installMode
    }

    /// 校验失败原因（用于 `pin-invalid reason=...`）；nil = 合法。
    public func validationFailure() -> String? {
        if protocolVersion != GateProtocol.version { return "protocol" }
        if !GateRequirement.isValidIdentifier(clientIdentifier) { return "client-identifier" }
        if !GateRequirement.isValidCDHash(clientCDHash) { return "client-cdhash" }
        if !GateRequirement.isValidIdentifier(daemonIdentifier) { return "daemon-identifier" }
        if !GateRequirement.isValidCDHash(daemonCDHash) { return "daemon-cdhash" }
        return nil
    }

    public func validated() throws -> Pin {
        if let reason = validationFailure() {
            throw GatePinError.invalid(reason)
        }
        return self
    }

    public var clientRequirement: String? {
        try? GateRequirement.clientRequirement(identifier: clientIdentifier, cdhash: clientCDHash)
    }

    public var daemonRequirement: String? {
        try? GateRequirement.daemonRequirement(identifier: daemonIdentifier, cdhash: daemonCDHash)
    }
}

public enum GatePinError: Error, Equatable {
    case invalid(String)
}

public enum PinLoadResult: Equatable {
    case ok(Pin)
    case missing
    case invalid(reason: String)
}

// MARK: - State

public struct GateState: Equatable, Sendable {
    public var gateOwned: Bool
    public var desired: Bool
    public var updatedAt: Date

    public init(gateOwned: Bool, desired: Bool, updatedAt: Date = Date()) {
        self.gateOwned = gateOwned
        self.desired = desired
        self.updatedAt = updatedAt
    }
}

public enum StateLoadResult: Equatable {
    /// legacy=true：旧格式缺 desired（已按 false 补，调用方可写回归一化）。
    case ok(GateState, legacy: Bool)
    case missing
    case corrupt(reason: String)
}

// MARK: - GateStore

public struct GateStoreConfiguration: Equatable {
    public var pinPath: String
    public var statePath: String
    public var supportDirectory: String
    /// 生产 daemon：true（chown root:wheel + chmod 755/644）；测试/TestHost：false（跳过 chown）
    public var enforceOwnership: Bool

    public init(
        pinPath: String,
        statePath: String,
        supportDirectory: String? = nil,
        enforceOwnership: Bool = false
    ) {
        self.pinPath = pinPath
        self.statePath = statePath
        if let supportDirectory {
            self.supportDirectory = supportDirectory
        } else {
            self.supportDirectory = (statePath as NSString).deletingLastPathComponent
        }
        self.enforceOwnership = enforceOwnership
    }
}

/// 原子写入状态文件并读取 pin/state。
public final class GateStore {
    public let configuration: GateStoreConfiguration
    private let now: () -> Date
    private let lock = NSLock()

    public init(configuration: GateStoreConfiguration, now: @escaping () -> Date = Date.init) {
        self.configuration = configuration
        self.now = now
    }

    public var pinPath: String { configuration.pinPath }
    public var statePath: String { configuration.statePath }

    // MARK: Pin

    public func loadPin() -> PinLoadResult {
        let path = configuration.pinPath
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let pin = try PropertyListDecoder().decode(Pin.self, from: data)
            if let reason = pin.validationFailure() { return .invalid(reason: reason) }
            return .ok(pin)
        } catch {
            return .invalid(reason: "decode")
        }
    }

    // MARK: State

    public func loadState() -> StateLoadResult {
        lock.lock(); defer { lock.unlock() }
        return loadStateLocked()
    }

    private func loadStateLocked() -> StateLoadResult {
        let path = configuration.statePath
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        let data: Data
        do { data = try Data(contentsOf: URL(fileURLWithPath: path)) } catch {
            return .corrupt(reason: "read")
        }
        return decodeState(data)
    }

    private struct RawState: Decodable {
        let gate_owned: Bool?
        let desired: Bool?
        let updated_at: RawStateDate?
    }

    private struct RawStateDate: Decodable {
        let date: Date
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let date = try? container.decode(Date.self) {
                self.date = date
                return
            }
            if let text = try? container.decode(String.self) {
                if let date = GateStore.parseISO8601(text) {
                    self.date = date
                    return
                }
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "updated_at")
        }
    }

    private func decodeState(_ data: Data) -> StateLoadResult {
        let raw: RawState
        do {
            raw = try PropertyListDecoder().decode(RawState.self, from: data)
        } catch {
            return .corrupt(reason: "decode")
        }
        guard let gateOwned = raw.gate_owned else {
            return .corrupt(reason: "missing-gate-owned")
        }
        let legacy = raw.desired == nil
        let desired = raw.desired ?? false
        let updatedAt = raw.updated_at?.date ?? now()
        return .ok(GateState(gateOwned: gateOwned, desired: desired, updatedAt: updatedAt), legacy: legacy)
    }

    /// 写入 state（原子 rename + fsync；权限 644；root:wheel 见 enforceOwnership）。
    @discardableResult
    public func saveState(gateOwned: Bool, desired: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return saveStateLocked(GateState(gateOwned: gateOwned, desired: desired, updatedAt: now()))
    }

    @discardableResult
    public func saveState(_ state: GateState) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return saveStateLocked(state)
    }

    private struct WireState: Encodable {
        let gate_owned: Bool
        let desired: Bool
        let updated_at: String
    }

    private func saveStateLocked(_ state: GateState) -> Bool {
        let wire = WireState(
            gate_owned: state.gateOwned,
            desired: state.desired,
            updated_at: GateStore.formatISO8601(state.updatedAt)
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        guard let data = try? encoder.encode(wire) else { return false }
        return atomicWrite(data, to: configuration.statePath)
    }

    // MARK: Atomic write

    private func ensureDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return false }
        } else {
            do {
                try FileManager.default.createDirectory(
                    atPath: path,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: GatePaths.supportDirectoryPermissions]
                )
            } catch {
                return false
            }
        }
        _ = chmod(path, mode_t(GatePaths.supportDirectoryPermissions))
        if configuration.enforceOwnership {
            if chown(path, 0, 0) != 0 { return false }
        }
        return true
    }

    private func atomicWrite(_ data: Data, to path: String) -> Bool {
        let directory = (path as NSString).deletingLastPathComponent
        guard ensureDirectory(directory) else { return false }
        let tempPath = path + ".tmp.\(getpid()).\(UUID().uuidString)"
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { return false }
        var writeOK = true
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
            }
            if written <= 0 {
                if written < 0 && errno == EINTR { continue }
                writeOK = false
                break
            }
            offset += written
        }
        if writeOK && fsync(fd) != 0 { writeOK = false }
        close(fd)
        guard writeOK else {
            unlink(tempPath)
            return false
        }
        guard rename(tempPath, path) == 0 else {
            unlink(tempPath)
            return false
        }
        _ = chmod(path, mode_t(GatePaths.filePermissions))
        if configuration.enforceOwnership {
            if chown(path, 0, 0) != 0 { return false }
        }
        let dirFD = Darwin.open(directory, O_RDONLY)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            close(dirFD)
        }
        return true
    }

    // MARK: ISO8601

    public static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    public static func parseISO8601(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }
}

// MARK: - Self CDHash

/// 读取自身可执行体的 CDHash（40 位小写 hex）。
/// 主路：SecCodeCopySelf + SecCodeCopyStaticCode + SecCodeCopySigningInformation；
/// 退路：/usr/bin/codesign --display --verbose=4 --arch arm64 解析 `CDHash=`。
public enum SelfCDHash {
    /// 首取的 CDHash（先 Security，后 codesign）。
    public static func current(executablePath: String? = nil) -> String? {
        availableHashes(executablePath: executablePath).first
    }

    /// 所有可得哈希（Security 的 unique 与 codesign 的 arm64/默认切片），去重保序。
    public static func availableHashes(executablePath: String? = nil) -> [String] {
        var result: [String] = []
        if let hash = fromSecurityFramework(), hash.count == 40 {
            result.append(hash)
        }
        let path = executablePath ?? defaultExecutablePath()
        if let hash = fromCodesign(executablePath: path, architecture: "arm64"), !result.contains(hash) {
            result.append(hash)
        }
        if let hash = fromCodesign(executablePath: path, architecture: nil), !result.contains(hash) {
            result.append(hash)
        }
        return result
    }

    public static func fromSecurityFramework() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else { return nil }
        if let unique = info[kSecCodeInfoUnique as String] as? Data, unique.count == 20 {
            return hexString(unique)
        }
        if let hashes = info[kSecCodeInfoCdHashes as String] as? [Data], let first = hashes.first, first.count == 20 {
            return hexString(first)
        }
        return nil
    }

    /// 自身签名标识（kSecCodeInfoIdentifier；测试/诊断用）。
    public static func signingIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else { return nil }
        return info[kSecCodeInfoIdentifier as String] as? String
    }

    public static func fromCodesign(executablePath: String, architecture: String? = "arm64") -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        var arguments = ["--display", "--verbose=4"]
        if let architecture {
            arguments.append(contentsOf: ["--arch", architecture])
        }
        arguments.append(executablePath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        return parseCodesignOutput(text)
    }

    public static func parseCodesignOutput(_ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "CDHash=([0-9a-f]{40})") else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    public static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    public static func defaultExecutablePath() -> String {
        if let path = Bundle.main.executablePath, !path.isEmpty { return path }
        let argv0 = CommandLine.arguments.first ?? ""
        if argv0.hasPrefix("/") { return argv0 }
        return (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(argv0)
    }
}

/// 自身 CDHash 与 pin.daemon_cdhash 的比对判定（纯函数，便于单测注入）。
public enum SelfCheck {
    public static func passes(expected: String?, candidates: [String]) -> Bool {
        guard let expected, !expected.isEmpty else { return false }
        return candidates.contains(expected)
    }
}
