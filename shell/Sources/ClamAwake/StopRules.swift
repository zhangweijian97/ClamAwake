// ClamAwake 自动停止策略（电量阈值 / 热压力 / 倒计时）
// GPL-3.0，见仓库 LICENSE
//
// 纯策略与副作用分离：本文件的 StopRules / StopPolicy 可单测（无 I/O）；
// 采样（IOPS / ProcessInfo）、定时器、停止动作留在 StatusBarController。
// 触发顺序与 LidKeep KeepPolicy.evaluate 同序：热压力 → 倒计时 → 电量。

import Foundation
import IOKit.ps

/// 热压力级别（对齐 ProcessInfo.ThermalState 的 0..3）
enum ThermalLevel: Int, Comparable {
    case nominal = 0, fair = 1, serious = 2, critical = 3

    static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var name: String {
        switch self {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        }
    }
}

/// 自动停止原因（status 的 last_auto_stop 值）
enum AutoStopReason: String {
    case battery
    case thermal
    case countdown
}

/// 自动停止规则配置（UserDefaults 持久化，键见 Key）
struct StopRules: Equatable {
    enum Key {
        static let batteryEnabled = "autoStopBatteryEnabled"
        static let batteryPercent = "autoStopBatteryPercent"
        static let thermalEnabled = "autoStopThermalEnabled"
        static let countdownMinutes = "autoStopCountdownMinutes"
    }

    static let batteryStopPercentRange = 5...95
    static let countdownMinutesRange = 1...1440
    /// 菜单里直接可选的电量阈值档位（自定义走 CLI）
    static let batteryPresets = [10, 15, 20, 25, 30, 40, 50]
    /// 菜单里直接可选的倒计时时长（分钟；0=关闭）
    static let countdownPresets = [0, 15, 30, 60, 120]

    var batteryStopEnabled: Bool = true
    var batteryStopPercent: Int = 20
    var thermalStopEnabled: Bool = true
    var countdownMinutes: Int = 0

    static func validBatteryPercent(_ value: Int) -> Bool {
        batteryStopPercentRange.contains(value)
    }

    static func validCountdownMinutes(_ value: Int) -> Bool {
        countdownMinutesRange.contains(value)
    }

    static func clampedBatteryPercent(_ value: Int) -> Int {
        min(max(value, batteryStopPercentRange.lowerBound), batteryStopPercentRange.upperBound)
    }

    static func load(from defaults: UserDefaults) -> StopRules {
        var rules = StopRules()
        if defaults.object(forKey: Key.batteryEnabled) != nil {
            rules.batteryStopEnabled = defaults.bool(forKey: Key.batteryEnabled)
        }
        if defaults.object(forKey: Key.batteryPercent) != nil {
            rules.batteryStopPercent = clampedBatteryPercent(defaults.integer(forKey: Key.batteryPercent))
        }
        if defaults.object(forKey: Key.thermalEnabled) != nil {
            rules.thermalStopEnabled = defaults.bool(forKey: Key.thermalEnabled)
        }
        if defaults.object(forKey: Key.countdownMinutes) != nil {
            let minutes = defaults.integer(forKey: Key.countdownMinutes)
            rules.countdownMinutes = validCountdownMinutes(minutes) ? minutes : 0
        }
        return rules
    }

    func save(to defaults: UserDefaults) {
        defaults.set(batteryStopEnabled, forKey: Key.batteryEnabled)
        defaults.set(batteryStopPercent, forKey: Key.batteryPercent)
        defaults.set(thermalStopEnabled, forKey: Key.thermalEnabled)
        defaults.set(countdownMinutes, forKey: Key.countdownMinutes)
    }
}

/// 一次评估的输入读数
struct StopSample: Equatable {
    var onBattery: Bool
    var batteryPercent: Int?
    var thermal: ThermalLevel
    /// 单调时钟秒（ProcessInfo.systemUptime；单元测试可用任意数）
    var now: TimeInterval
    /// 倒计时截止时间（同一单调时钟秒）；nil = 未启用倒计时
    var countdownDeadline: TimeInterval?
}

enum StopPolicy {
    /// 先命中先返回：热压力 → 倒计时 → 电量。无命中返回 nil。
    static func evaluate(rules: StopRules, sample: StopSample) -> AutoStopReason? {
        if rules.thermalStopEnabled, sample.thermal >= .serious {
            return .thermal
        }
        if let deadline = sample.countdownDeadline, sample.now >= deadline {
            return .countdown
        }
        if rules.batteryStopEnabled, sample.onBattery, let percent = sample.batteryPercent,
           percent <= rules.batteryStopPercent {
            return .battery
        }
        return nil
    }
}

// MARK: - 系统读数采样（带测试注入钩子）

struct BatteryReading: Equatable {
    var onBattery: Bool
    var percent: Int?
}

enum SystemSampler {
    /// 测试钩子（仅环境变量非空时生效；生产不设即走真实读数）：
    ///   CLAMAWAKE_TEST_BATTERY_PERCENT=25 / CLAMAWAKE_TEST_ON_BATTERY=1|0 / CLAMAWAKE_TEST_THERMAL=serious
    static func batteryStatus() -> BatteryReading {
        let env = ProcessInfo.processInfo.environment
        var overrideOnBattery: Bool?
        if let raw = env["CLAMAWAKE_TEST_ON_BATTERY"], let parsed = parseBoolOverride(raw) {
            overrideOnBattery = parsed
        }
        var overridePercent: Int?
        if let raw = env["CLAMAWAKE_TEST_BATTERY_PERCENT"], let value = Int(raw) {
            overridePercent = min(max(value, 0), 100)
        }

        var real = BatteryReading(onBattery: false, percent: nil)
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in sources {
                guard let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
                let state = desc[kIOPSPowerSourceStateKey] as? String
                let current = desc[kIOPSCurrentCapacityKey] as? Int
                let maximum = desc[kIOPSMaxCapacityKey] as? Int
                // 向下取整：20.6% → 20%，宁可早停 1% 不晚停
                let percent: Int? = (current != nil && maximum != nil)
                    ? Self.batteryPercent(current: current!, maximum: maximum!) : nil
                // 只认电池类电源（InternalBattery）；UPS 等不参与
                if let type = desc[kIOPSTypeKey] as? String, type != kIOPSInternalBatteryType { continue }
                real = BatteryReading(onBattery: state == kIOPSBatteryPowerValue, percent: percent)
                break
            }
        }
        return BatteryReading(onBattery: overrideOnBattery ?? real.onBattery,
                             percent: overridePercent ?? real.percent)
    }

    /// 测试环境变量布尔解析：仅 1/0/true/false 生效，空串/非法值按未设处理
    static func parseBoolOverride(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "1", "true": return true
        case "0", "false": return false
        default: return nil
        }
    }

    /// 电量百分比：整数向下取整（20.6% → 20%），值域非法返回 nil
    static func batteryPercent(current: Int, maximum: Int) -> Int? {
        guard maximum > 0, current >= 0, current <= maximum else { return nil }
        return Int((Double(current) / Double(maximum) * 100.0).rounded(.down))
    }

    static func thermalLevel() -> ThermalLevel {
        if let raw = ProcessInfo.processInfo.environment["CLAMAWAKE_TEST_THERMAL"]?.lowercased() {
            switch raw {
            case "nominal": return .nominal
            case "fair": return .fair
            case "serious": return .serious
            case "critical": return .critical
            default: break
            }
        }
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious   // 未知热压力值 fail-safe：按 serious 处理
        }
    }
}

// MARK: - 事件日志（过夜验证读数）

enum ShellEventLog {
    static var fileURL: URL {
        // 测试钩子：集成测试把日志写到临时目录，不污染真实运行日志
        if let dir = ProcessInfo.processInfo.environment["CLAMAWAKE_TEST_LOG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("shell.log")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ClamAwake/shell.log")
    }

    static func append(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: data)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
