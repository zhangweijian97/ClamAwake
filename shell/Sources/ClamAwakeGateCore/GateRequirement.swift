// ClamAwake 开关免密 B — 客户端/服务端 CDHash requirement 构造与校验
// GPL-3.0，见仓库 LICENSE
//
// ad-hoc + Hardened Runtime 下锁定身份：identifier + cdhash（不含 anchor/team）。
// 服务端 listener 用同一串做 NSXPCListener.setConnectionCodeSigningRequirement，
// delegate 兜底用 SecCodeCopyGuestWithAttributes + SecCodeCheckValidity 做同等校验。

import Foundation
import Security

public enum GateRequirementError: Error, Equatable, CustomStringConvertible {
    case invalidIdentifier(String)
    case invalidCDHash(String)
    case uncompilableRequirement(String)

    public var description: String {
        switch self {
        case .invalidIdentifier(let value): return "invalid identifier: \(value)"
        case .invalidCDHash(let value): return "invalid cdhash: \(value)"
        case .uncompilableRequirement(let value): return "invalid requirement: \(value)"
        }
    }
}

public enum GateRequirement {
    /// identifier 允许字符：字母数字点横线（非空）
    public static let identifierPattern = "^[A-Za-z0-9.-]+$"
    /// CDHash：40 位小写 hex
    public static let cdhashPattern = "^[0-9a-f]{40}$"

    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return value.range(of: identifierPattern, options: .regularExpression) != nil
    }

    public static func isValidCDHash(_ value: String) -> Bool {
        value.range(of: cdhashPattern, options: .regularExpression) != nil
    }

    /// "identifier \"<id>\" and cdhash H\"<40hex>\""（客户端锁定服务端即用此串）
    public static func requirement(identifier: String, cdhash: String) throws -> String {
        guard isValidIdentifier(identifier) else { throw GateRequirementError.invalidIdentifier(identifier) }
        guard isValidCDHash(cdhash) else { throw GateRequirementError.invalidCDHash(cdhash) }
        return "identifier \"\(identifier)\" and cdhash H\"\(cdhash)\""
    }

    public static func clientRequirement(identifier: String, cdhash: String) throws -> String {
        try requirement(identifier: identifier, cdhash: cdhash)
    }

    public static func daemonRequirement(identifier: String, cdhash: String) throws -> String {
        try requirement(identifier: identifier, cdhash: cdhash)
    }

    /// 用 Security.framework 编译 requirement 串，返回 OSStatus（errSecSuccess = 0 通过）。
    public static func compileStatus(_ requirementText: String) -> OSStatus {
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(requirementText as CFString, [], &requirement)
    }

    public static func isValidRequirement(_ requirementText: String) -> Bool {
        compileStatus(requirementText) == errSecSuccess
    }

    /// 编译后回读规范文本（单测用；也便于日志展示）。
    public static func compiledText(_ requirementText: String) -> String? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }
}

/// 对运行中进程做 requirement 校验（delegate 兜底；不降级为无校验）。
public enum GateCodeCheck {
    public static func checkProcess(pid: pid_t, requirementText: String) -> Bool {
        let attributes = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        var guest: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess,
              let guest else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(guest, [], requirement) == errSecSuccess
    }

    /// 对磁盘上的静态代码（可执行体/bundle）做 requirement 校验。
    public static func checkStaticCode(atPath path: String, requirementText: String) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess
    }
}
