// ClamAwake 开关免密 B — 掌闸纯策略与统一测试环境门禁
// GPL-3.0，见仓库 LICENSE
//
// 本文件只放纯判定（无 I/O、无 XPC）：路径选择、两拍/确认判定、prompt 文案、确认窗文案、
// 取消/超时终态映射、启动自动恢复判定、以及全部 CLAMAWAKE_TEST_* 的统一双门禁。
// 设计依据：设计/2026-12-29-开关免密-B-root掌闸服务实施单.md §4.2/§4.3/§5.2/§5.4/§9.2。

import Foundation
import Security

// MARK: - 测试环境门禁（§9.2 + 评审 C-1：代码签名身份绑定）

/// 全部 CLAMAWAKE_TEST_* 的统一入口。评审 C-1 起，测试模式绑定**进程代码签名身份**，
/// 仅当以下四条同时成立才生效（纯函数 `evaluate`；`active` 在进程内单次求值）：
///   (a) CLAMAWAKE_TEST_PORT 非空；
///   (b) Bundle.main.bundleIdentifier 非 nil 且 != 生产 id；
///   (c) 代码签名 identifier（SecCodeCopySelf → kSecCodeInfoIdentifier）== bundle id；
///   (d) 代码签名 identifier != 生产 id。
/// symlink/裸路径启动真构建（bundleID=nil）→ 不生效；改 Info.plist 不重签（codeID=生产 id）→ 不生效；
/// 测试副本改 bundle id 后按默认方式重签（identifier=CFBundleIdentifier）→ codeID==bundleID → 生效。
/// 读取点禁止裸读 ProcessInfo.environment。
enum TestEnvironment {
    static let productionBundleID = "com.clamawake.app"
    static let portKey = "CLAMAWAKE_TEST_PORT"

    enum Key {
        static let port = "CLAMAWAKE_TEST_PORT"
        static let sleepGuard = "CLAMAWAKE_TEST_SLEEP_GUARD"
        static let logDir = "CLAMAWAKE_TEST_LOG_DIR"
        static let batteryPercent = "CLAMAWAKE_TEST_BATTERY_PERCENT"
        static let onBattery = "CLAMAWAKE_TEST_ON_BATTERY"
        static let thermal = "CLAMAWAKE_TEST_THERMAL"
        static let enginePath = "CLAMAWAKE_TEST_ENGINE_PATH"
        static let engineFakeRunning = "CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING"
        static let gateService = "CLAMAWAKE_TEST_GATE_SERVICE"
        static let gatePin = "CLAMAWAKE_TEST_GATE_PIN"
        static let gateFile = "CLAMAWAKE_TEST_GATE_FILE"
        static let gateConfirm = "CLAMAWAKE_TEST_GATE_CONFIRM"

        /// 全部门禁变量（逐项核对用）
        static let all: [String] = [
            port, sleepGuard, logDir, batteryPercent, onBattery, thermal, enginePath, engineFakeRunning,
            gateService, gatePin, gateFile, gateConfirm,
        ]
    }

    /// 当前进程自身代码签名 identifier（SecCodeCopySelf + kSecCodeInfoIdentifier）。
    /// 取不到（未签名/异常）→ nil → 门禁 fail-closed 不生效。
    static func currentCodeSigningIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let infoCF, let dictionary = infoCF as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoIdentifier as String] as? String
    }

    /// 纯函数：四条件同时成立才生效（可单测；不读进程环境/签名）。
    static func evaluate(port: String?, bundleID: String?, codeID: String?) -> Bool {
        guard let port, !port.isEmpty else { return false }
        guard let bundleID, !bundleID.isEmpty, bundleID != productionBundleID else { return false }
        guard let codeID, !codeID.isEmpty, codeID != productionBundleID else { return false }
        return codeID == bundleID
    }

    /// 纯函数便捷形态：从环境字典取 PORT。
    static func isActive(bundleID: String?, codeID: String?, environment: [String: String]) -> Bool {
        evaluate(port: environment[portKey], bundleID: bundleID, codeID: codeID)
    }

    /// 启动时单次求值（进程内不变）：bundle id 与代码签名 identifier 必须一致且均为非生产。
    static let active: Bool = evaluate(
        port: ProcessInfo.processInfo.environment[portKey],
        bundleID: Bundle.main.bundleIdentifier,
        codeID: currentCodeSigningIdentifier()
    )

    /// 可注入版本的钩子读取（纯函数；单测逐变量核对门禁）。未生效或空串一律 nil。
    static func value(_ key: String, bundleID: String?, codeID: String?, environment: [String: String]) -> String? {
        guard isActive(bundleID: bundleID, codeID: codeID, environment: environment) else { return nil }
        guard let raw = environment[key], !raw.isEmpty else { return nil }
        return raw
    }

    /// 生产读取点：active 为真才看环境变量。
    static func value(_ key: String) -> String? {
        guard active else { return nil }
        guard let raw = ProcessInfo.processInfo.environment[key], !raw.isEmpty else { return nil }
        return raw
    }

    static var portOverride: String? { value(Key.port) }
    static var sleepGuardOverride: String? { value(Key.sleepGuard) }
    static var logDirectory: String? { value(Key.logDir) }
    static var batteryPercentOverride: String? { value(Key.batteryPercent) }
    static var onBatteryOverride: String? { value(Key.onBattery) }
    static var thermalOverride: String? { value(Key.thermal) }
    static var enginePath: String? { value(Key.enginePath) }
    /// 测试假引擎模式：启动 stub 后直接进入 running（不建真实虚拟屏、不查询 CoreGraphics）。
    /// 仅双门禁生效；生产 bundle id 下恒 false。用于集成测试避免真实 vd-engine 的虚拟屏泄漏。
    static var engineFakeRunningEnabled: Bool {
        guard let raw = value(Key.engineFakeRunning)?.lowercased() else { return false }
        return ["1", "on", "true", "yes"].contains(raw)
    }
    static var gateServiceName: String? { value(Key.gateService) }
    static var gatePinPath: String? { value(Key.gatePin) }
    static var gateFile: String? { value(Key.gateFile) }
    static var gateConfirm: String? { value(Key.gateConfirm) }
}

// MARK: - 基础模型

/// 掌闸服务探测状态（status 的 gate_service 字段值）。
enum GateServiceState: String, Equatable, CaseIterable {
    case ready
    case notInstalled = "not_installed"
    case unavailable
    case mismatch

    var label: String { rawValue }
}

/// 入口路径：服务 ready → 服务路径；否则回退 osascript（唯一回退点=操作入口）。
enum GatePath: String, Equatable {
    case service
    case fallback
}

/// 会改闸的 CLI 命令（两拍判定对象）。
enum GateCommand: String, Equatable, CaseIterable {
    case start
    case stop
    case toggle
    case modeBattery = "mode battery"
    case modePlugged = "mode plugged"
    case quit

    init?(request: String) {
        switch request {
        case "start": self = .start
        case "stop": self = .stop
        case "toggle": self = .toggle
        case "mode battery": self = .modeBattery
        case "mode plugged": self = .modePlugged
        case "quit": self = .quit
        default: return nil
        }
    }
}

/// 闸操作来源（决定是否弹 App 内确认窗、XPC reason 前缀与日志 source）。
enum GateSource: String, Equatable {
    case cli
    case menu
    case resume
    case auto
    case engine
    case termination
    case maintenance
    case reconnect
    case residual
    case install
}

/// 一次闸操作的终态结果（status 的 gate_last_result 字段值）。
enum GateOperationResult: String, Equatable {
    case applied
    case cancelled
    case timeout
    case failed
}

/// 操作入口快照（GatePolicy 的全部输入）。
struct GateSnapshot: Equatable {
    var mode: KeepAliveMode
    var keepAliveOn: Bool
    var protecting: Bool
    var actualGate: Bool
    var leaseHeld: Bool
    var serviceState: GateServiceState
    var applying: Bool
    var confirming: Bool
    var preflightOK: Bool

    init(
        mode: KeepAliveMode,
        keepAliveOn: Bool,
        protecting: Bool,
        actualGate: Bool,
        leaseHeld: Bool,
        serviceState: GateServiceState,
        applying: Bool = false,
        confirming: Bool = false,
        preflightOK: Bool = true
    ) {
        self.mode = mode
        self.keepAliveOn = keepAliveOn
        self.protecting = protecting
        self.actualGate = actualGate
        self.leaseHeld = leaseHeld
        self.serviceState = serviceState
        self.applying = applying
        self.confirming = confirming
        self.preflightOK = preflightOK
    }
}

/// 一条闸操作意图：hold/release + 解析后的命令（toggle 已解析为 start/stop）+ 原因。
struct GateIntent: Equatable {
    enum Kind: String, Equatable {
        case hold
        case release
    }
    var kind: Kind
    var command: GateCommand
    var reason: String
    /// 原始 CLI 请求串（toggle 保留 toggle；供 ControlAuth 与日志 source 使用）
    var requestText: String
    var source: GateSource

    init(kind: Kind, command: GateCommand, reason: String? = nil,
         requestText: String? = nil, source: GateSource = .cli) {
        self.kind = kind
        self.command = command
        self.reason = reason ?? command.rawValue
        self.requestText = requestText ?? command.rawValue
        self.source = source
    }

    /// XPC reason（仅日志用途；≤120 字符）。
    var xpcReason: String { GatePolicy.xpcReason(source: source, reason: reason) }
}

/// 确认窗结果（replaced 语义=被新确认替换=取消，但日志如实记 replaced）。
enum GateConfirmResult: String, Equatable {
    case allowed
    case cancelled
    case timeout
    case replaced

    var isAllowed: Bool { self == .allowed }

    /// 归一到操作终态：replaced 按取消处理。
    var terminalResult: GateOperationResult {
        switch self {
        case .allowed: return .applied
        case .cancelled, .replaced: return .cancelled
        case .timeout: return .timeout
        }
    }
}

/// 取消/超时/失败后的流程终态（§5.2 映射；供单测与控制器共用）。
enum GateTerminalAction: Equatable {
    case applied
    case rollback
    case noOp
    case modeUnchanged
    case quitCancelled
    case quitAnyway
}

/// 启动自动恢复判定（§4.2）。
enum GateResumeDecision: Equatable {
    case noOp
    case allowBattery
    case allowPlugged
    case denyClear
    case `defer`
    /// 0.4.1（goal-0c75e0）：服务有 pin 但暂不可达（daemon 冷启动/被 bootout）。
    /// 与 defer 同性质：不启动引擎、不回退密码窗，短间隔重试等服务就绪后自动 hold。
    case deferServiceUnavailable
    case fallback
}

/// 启动自动恢复许可票据（评审 C-2）：绑定评估当时的 mode / 路径 / desired，
/// 只能用于当时评估的 mode 与 allowed 路径，不得跨档或转成服务路径无确认 hold。
struct GateResumeTicket: Equatable {
    let decision: GateResumeDecision
    let mode: KeepAliveMode
    let serviceState: GateServiceState
    let desired: Bool?

    /// 仅「ready + allowBattery + battery + desired=true」允许进入服务路径无确认 hold。
    var authorizesServiceBatteryHold: Bool {
        decision == .allowBattery && mode == .battery && serviceState == .ready && desired == true
    }

    /// 仅「评估为 fallback + battery」允许回退 osascript 路径（管理员密码窗；不涉 desired）。
    var authorizesFallbackBatteryHold: Bool {
        decision == .fallback && mode == .battery
    }
}

// MARK: - 纯策略

enum GatePolicy {
    /// XPC reason 构造（resume/maintenance/reconnect 用纯词；其余 `source:reason`）。
    static func xpcReason(source: GateSource, reason: String) -> String {
        switch source {
        case .resume: return "resume"
        case .maintenance: return "maintenance"
        case .reconnect: return "reconnect"
        default: return "\(source.rawValue):\(reason)"
        }
    }

    /// 入口路径：唯一回退点判据。
    static func path(for state: GateServiceState) -> GatePath {
        state == .ready ? .service : .fallback
    }

    private static func gateSatisfied(_ s: GateSnapshot) -> Bool {
        path(for: s.serviceState) == .service ? s.leaseHeld : s.actualGate
    }

    /// start 的补闸需求：电池档 + 未保活 + 预检过 + 未持租约（服务）/闸未落（回退）。
    static func startNeedsHold(_ s: GateSnapshot) -> Bool {
        s.mode == .battery && !s.keepAliveOn && s.preflightOK && !gateSatisfied(s)
    }

    /// 补闸/接管需求：保活中 + 预检过 + 未持租约（服务）/闸未落（回退）。
    /// 用于 mode battery（当前可能是 plugged，目标档 battery）；拉闸条件由调用方按档位判定。
    static func needHold(_ s: GateSnapshot) -> Bool {
        s.keepAliveOn && s.preflightOK && !gateSatisfied(s)
    }

    /// 撤闸需求（§5.2 记法）。
    static func needRelease(_ s: GateSnapshot) -> Bool {
        if path(for: s.serviceState) == .service {
            return s.leaseHeld || s.actualGate || s.applying || s.confirming
        }
        return s.actualGate || s.applying
    }

    /// 命令 → 闸操作意图；nil=不改闸（不两拍、不弹窗）。
    static func intent(for command: GateCommand, snapshot s: GateSnapshot) -> GateIntent? {
        switch command {
        case .start:
            guard startNeedsHold(s) else { return nil }
            return GateIntent(kind: .hold, command: .start, reason: "start")
        case .stop:
            guard needRelease(s) else { return nil }
            return GateIntent(kind: .release, command: .stop, reason: "stop")
        case .toggle:
            if !s.keepAliveOn {
                guard startNeedsHold(s) else { return nil }
                return GateIntent(kind: .hold, command: .start, reason: "start", requestText: "toggle")
            }
            guard needRelease(s) else { return nil }
            return GateIntent(kind: .release, command: .stop, reason: "stop", requestText: "toggle")
        case .modeBattery:
            guard needHold(s) else { return nil }
            return GateIntent(kind: .hold, command: .modeBattery, reason: "mode battery")
        case .modePlugged:
            guard needRelease(s) else { return nil }
            return GateIntent(kind: .release, command: .modePlugged, reason: "mode plugged")
        case .quit:
            guard needRelease(s) else { return nil }
            return GateIntent(kind: .release, command: .quit, reason: "quit")
        }
    }

    /// 进入 running 后的补闸意图（预检已在 start 时过；此处只判闸是否到位）。
    static func pullGuardIntent(snapshot s: GateSnapshot) -> GateIntent? {
        guard s.mode == .battery else { return nil }
        var t = s
        t.keepAliveOn = true
        t.preflightOK = true
        guard needHold(t) else { return nil }
        return GateIntent(kind: .hold, command: .start, reason: "start")
    }

    /// 两拍首拍判定：会改闸且需要用户在场 → true。非闸命令永不进两拍。
    static func needsTwoPit(for command: GateCommand, snapshot s: GateSnapshot) -> Bool {
        intent(for: command, snapshot: s) != nil
    }

    /// 四个动作文案（确认窗标题）。
    static func confirmTitle(for intent: GateIntent) -> String {
        switch (intent.kind, intent.command) {
        case (.hold, .modeBattery):
            return "允许切换到『任何情况都不睡』？"
        case (.hold, _):
            return "允许开启合盖不睡眠？"
        case (.release, .stop):
            return "允许关闭合盖不睡眠？"
        case (.release, .modePlugged):
            return "允许切换到『只在充电时不睡』？"
        case (.release, .quit):
            return "允许退出 ClamAwake？"
        default:
            return intent.kind == .hold ? "允许开启合盖不睡眠？" : "允许关闭合盖不睡眠？"
        }
    }

    static func confirmBody(for intent: GateIntent) -> String {
        switch (intent.kind, intent.command) {
        case (.hold, .modeBattery):
            return "将启用系统级禁睡"
        case (.hold, _):
            return "电池档将启用系统级禁睡（pmset disablesleep=1），合盖后保持运行"
        case (.release, .stop):
            return "将撤除系统级禁睡并恢复默认睡眠"
        case (.release, .modePlugged):
            return "将撤除系统级禁睡；保活继续但电池上合盖会睡"
        case (.release, .quit):
            return "将先关闭保活并撤除系统级禁睡，然后退出"
        default:
            return ""
        }
    }

    /// 确认窗（NSAlert）的标题与说明全文（含来源与 120s 超时提示）。
    static func confirmCopy(for intent: GateIntent) -> (title: String, message: String) {
        let cmd = intent.requestText.isEmpty ? intent.command.rawValue : intent.requestText
        let footer = "由命令行/智能体发起：ClamAwake \(cmd)；点击允许即可，无需输入管理员密码；120 秒未选择视为取消"
        return (confirmTitle(for: intent), confirmBody(for: intent) + "。" + footer)
    }

    /// 首拍 prompt_text（服务模式=确认窗措辞；回退=0.3.11 管理员授权窗措辞）。
    static func promptText(intent: GateIntent, path: GatePath, command: GateCommand) -> String {
        let effective = intent.command
        if path == .service {
            if intent.kind == .hold {
                return "即将弹出确认窗：请先告知用户「ClamAwake 将弹出确认窗，请点击『允许』以开启合盖不睡眠（无需输入管理员密码）」，用户准备好后重新执行本命令"
            }
            let actionText: String
            switch effective {
            case .modePlugged: actionText = "切换到只在充电时不睡"
            case .quit: actionText = "退出 ClamAwake"
            default: actionText = "关闭保活并恢复系统默认睡眠"
            }
            return "即将弹出确认窗：请先告知用户「ClamAwake 将弹出确认窗，请点击『允许』以\(actionText)（无需输入管理员密码）」，用户准备好后重新执行本命令"
        }
        if intent.kind == .hold {
            if effective == .modeBattery {
                return "即将弹出管理员授权窗：请先告知用户「输密码以切换到任何情况都不睡」，用户准备好后重新执行本命令"
            }
            return "即将弹出管理员授权窗：请先告知用户「输密码以允许合盖不睡眠」，用户准备好后重新执行本命令"
        }
        switch effective {
        case .modePlugged:
            return "即将弹出管理员授权窗：请先告知用户「输密码以切换到只在充电时不睡」，用户准备好后重新执行本命令"
        case .quit:
            return "即将弹出管理员授权窗：请先告知用户「输密码以退出 ClamAwake（会先撤除系统级禁睡）」，用户准备好后重新执行本命令"
        default:
            return "即将弹出管理员授权窗：请先告知用户「输密码以恢复系统默认睡眠」，用户准备好后重新执行本命令"
        }
    }

    /// 取消/超时/失败后的终态动作（§5.2 表）。
    static func terminalAction(for command: GateCommand, path: GatePath, result: GateOperationResult) -> GateTerminalAction {
        if result == .applied { return .applied }
        switch command {
        case .start:
            return .rollback
        case .stop:
            return .noOp
        case .modeBattery, .modePlugged:
            return .modeUnchanged
        case .quit:
            if path == .fallback { return .quitAnyway }
            // 服务模式：确认取消/超时 → 不退出；允许后 release 失败 → 仍退出（invalidate 兜底）
            return result == .failed ? .quitAnyway : .quitCancelled
        case .toggle:
            return .noOp
        }
    }

    /// 启动自动恢复判定（§4.2 / §9.3）：唯一授权=daemon desired；本地键只是提示。
    static func resumeDecision(
        localResumeKey: Bool,
        serviceState: GateServiceState,
        desired: Bool?,
        keepAliveMode: KeepAliveMode,
        preflightOK: Bool
    ) -> GateResumeDecision {
        guard localResumeKey else { return .noOp }
        // 0.4.1：unavailable 是暂态（daemon 按需拉起需要时间），defer 重试而非退回密码窗；
        // not_installed / mismatch 是持久态，回退密码路径才有意义。
        if serviceState == .unavailable { return .deferServiceUnavailable }
        guard serviceState == .ready else { return .fallback }
        guard let desired else { return .defer }
        if keepAliveMode == .plugged { return .allowPlugged }
        if desired { return preflightOK ? .allowBattery : .defer }
        return .denyClear
    }

    /// 租约失联重连：仅当 daemon 现读 desired==true 才重发 hold。
    static func shouldReconnectHold(desired: Bool?) -> Bool {
        desired == true
    }
}
