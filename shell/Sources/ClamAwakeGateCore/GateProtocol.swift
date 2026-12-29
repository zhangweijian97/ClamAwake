// ClamAwake 开关免密 B — 掌闸服务线协议（App 与 daemon 共用）
// GPL-3.0，见仓库 LICENSE
//
// 窄协议：只有 hold / release / state 三种 op；没有执行命令或传 pmset 参数的入口。
// 请求/回复均为 JSON(Data)，经 NSXPC 的 ClamAwakeGateXPC.perform 传输。

import Foundation

public enum GateProtocol {
    /// 线协议版本（与 gate-service.sh 的 PROTOCOL_VERSION 对齐，单测防漂移）
    public static let version = 1
    /// 服务/App 版本串（协议回复的 service_version）
    public static let serviceVersion = "0.4.1"
    /// 生产 Mach 服务名
    public static let machService = "com.clamawake.gate"
    /// 请求体上限：4 KiB
    public static let maxRequestBytes = 4096
    /// daemon 接受并写入日志的 reason 上限（超出 → bad_request）
    public static let maxReasonLength = 160
    /// 客户端发送 reason 的建议上限（编码时截断到 120 字符）
    public static let recommendedReasonLength = 120
    /// 同时接受的连接数上限
    public static let maxConnections = 16
    /// 空闲退出等待秒数
    /// 0.4.1 起 5→30：空闲 5 秒退出让 daemon 频繁冷启动（登录恢复 probe 常赶不上，
    /// goal-0c75e0 的触发条件）；30 秒覆盖登录后 App 启动恢复窗口，又不会常驻。
    public static let idleExitSeconds: TimeInterval = 30
}

/// NSXPC 线接口：request = JSON(GateRequest)，reply = JSON(GateReply)。
@objc public protocol ClamAwakeGateXPC {
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}

public enum GateOp: String, Codable, Equatable, Sendable, CaseIterable {
    case hold
    case release
    case state
}

public enum GateErrorCode: String, Codable, Equatable, Sendable {
    case none = ""
    case badRequest = "bad_request"
    case unsupportedProtocol = "unsupported_protocol"
    case gateWriteFailed = "gate_write_failed"
    case gateClearFailed = "gate_clear_failed"
    case internalError = "internal"
}

/// 请求：{ "protocol_version": 1, "op": "hold"|"release"|"state", "reason": "..." }
public struct GateRequest: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var op: GateOp
    /// 仅用于日志；daemon 不以此构造任何命令
    public var reason: String

    public init(op: GateOp, reason: String = "", protocolVersion: Int = GateProtocol.version) {
        self.protocolVersion = protocolVersion
        self.op = op
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case op
        case reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        let rawOp = try container.decode(String.self, forKey: .op)
        guard let op = GateOp(rawValue: rawOp) else {
            throw DecodingError.dataCorruptedError(forKey: .op, in: container, debugDescription: "unknown op: \(rawOp)")
        }
        self.op = op
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(op.rawValue, forKey: .op)
        try container.encode(reason, forKey: .reason)
    }
}

/// 回复：所有字段恒定出现（缺失字段客户端按错误处理）。
public struct GateReply: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var serviceVersion: String
    public var ok: Bool
    /// GateErrorCode.rawValue；ok 时为 ""
    public var errorCode: String
    public var message: String
    public var leaseHeld: Bool
    public var leaseCount: Int
    public var gateOn: Bool
    public var gateOwned: Bool
    /// 自动恢复授权（root state 当前值；所有回复都带）
    public var desired: Bool
    public var gateCleared: Bool

    public init(
        protocolVersion: Int = GateProtocol.version,
        serviceVersion: String = GateProtocol.serviceVersion,
        ok: Bool,
        errorCode: String = GateErrorCode.none.rawValue,
        message: String = "",
        leaseHeld: Bool = false,
        leaseCount: Int = 0,
        gateOn: Bool = false,
        gateOwned: Bool = false,
        desired: Bool = false,
        gateCleared: Bool = false
    ) {
        self.protocolVersion = protocolVersion
        self.serviceVersion = serviceVersion
        self.ok = ok
        self.errorCode = errorCode
        self.message = message
        self.leaseHeld = leaseHeld
        self.leaseCount = leaseCount
        self.gateOn = gateOn
        self.gateOwned = gateOwned
        self.desired = desired
        self.gateCleared = gateCleared
    }

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case serviceVersion = "service_version"
        case ok
        case errorCode = "error_code"
        case message
        case leaseHeld = "lease_held"
        case leaseCount = "lease_count"
        case gateOn = "gate_on"
        case gateOwned = "gate_owned"
        case desired
        case gateCleared = "gate_cleared"
    }

    public var error: GateErrorCode? { GateErrorCode(rawValue: errorCode) }
}

/// 请求校验结果（daemon 据此决定回复 bad_request / unsupported_protocol）
public enum GateRequestValidation: Equatable, Sendable {
    case valid(GateRequest)
    case badRequest(String)
    case unsupportedProtocol(clientVersion: Int)
}

/// JSON 编解码辅助（Codable + JSONEncoder/JSONDecoder；未知字段忽略）。
public enum GateWire {
    private struct RawRequest: Decodable {
        let protocol_version: Int
        let op: String
        let reason: String?
    }

    /// 编码请求；reason 超过 120 字符时截断（仅日志用途）。
    public static func encodeRequest(_ request: GateRequest) -> Data {
        var trimmed = request
        if trimmed.reason.count > GateProtocol.recommendedReasonLength {
            trimmed.reason = String(trimmed.reason.prefix(GateProtocol.recommendedReasonLength))
        }
        return (try? JSONEncoder().encode(trimmed)) ?? Data("{}".utf8)
    }

    /// 直接解码请求（不含长度/协议版本校验；daemon 用 validateRequest）。
    public static func decodeRequest(_ data: Data) throws -> GateRequest {
        try JSONDecoder().decode(GateRequest.self, from: data)
    }

    /// 校验请求：大小 ≤ 4KiB → JSON 可解码 → 协议版本相等 → op 合法 → reason ≤ 160。
    public static func validateRequest(
        _ data: Data,
        expectedProtocolVersion: Int = GateProtocol.version
    ) -> GateRequestValidation {
        guard data.count <= GateProtocol.maxRequestBytes else {
            return .badRequest("too_large")
        }
        guard let raw = try? JSONDecoder().decode(RawRequest.self, from: data) else {
            return .badRequest("malformed")
        }
        guard raw.protocol_version == expectedProtocolVersion else {
            return .unsupportedProtocol(clientVersion: raw.protocol_version)
        }
        guard let op = GateOp(rawValue: raw.op) else {
            return .badRequest("unknown_op")
        }
        let reason = raw.reason ?? ""
        guard reason.count <= GateProtocol.maxReasonLength else {
            return .badRequest("reason_too_long")
        }
        return .valid(GateRequest(op: op, reason: reason, protocolVersion: raw.protocol_version))
    }

    public static func encodeReply(_ reply: GateReply) -> Data {
        (try? JSONEncoder().encode(reply)) ?? Data("{}".utf8)
    }

    /// 解码回复；字段缺失/类型不符抛错（调用方按错误处理）。未知字段忽略。
    public static func decodeReply(_ data: Data) throws -> GateReply {
        try JSONDecoder().decode(GateReply.self, from: data)
    }
}
