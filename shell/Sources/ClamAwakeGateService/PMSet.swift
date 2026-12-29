// ClamAwake 开关免密 B — pmset 写入抽象（固定参数、不经 shell）
// GPL-3.0，见仓库 LICENSE

import Foundation
import ClamAwakeGateCore
import Darwin

/// 禁睡闸读写抽象：生产用 PMSetRunner；TestHost 用 FileGateWriter（假闸文件）；单测注入 fake。
public protocol GateWriting: AnyObject {
    /// 写 `pmset -a disablesleep 1|0`（失败返回 false；不得抛出/崩溃）
    func setDisabled(_ on: Bool) -> Bool
    /// 读 `pmset -g` 的 SleepDisabled（读失败返回 nil）
    func readDisabled() -> Bool?
}

/// 生产 pmset 执行器：`/usr/bin/pmset` 固定参数，Process 直调（不经过 shell），带超时。
public final class PMSetRunner: GateWriting {
    public static let executablePath = "/usr/bin/pmset"
    public static let readArguments = ["-g"]
    public static let enableArguments = ["-a", "disablesleep", "1"]
    public static let disableArguments = ["-a", "disablesleep", "0"]

    public let executablePath: String
    public let timeout: TimeInterval

    public init(executablePath: String = PMSetRunner.executablePath, timeout: TimeInterval = 5.0) {
        self.executablePath = executablePath
        self.timeout = timeout
    }

    public func setDisabled(_ on: Bool) -> Bool {
        let arguments = on ? Self.enableArguments : Self.disableArguments
        guard let result = run(arguments) else { return false }
        return result.status == 0
    }

    public func readDisabled() -> Bool? {
        guard let result = run(Self.readArguments), result.status == 0 else { return nil }
        return Self.parseSleepDisabled(result.output)
    }

    /// 解析 `pmset -g` 输出中的 `SleepDisabled` 行（如 " SleepDisabled\t\t1"）。
    public static func parseSleepDisabled(_ text: String) -> Bool? {
        for line in text.split(separator: "\n") {
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if tokens.count >= 2, tokens[0].lowercased() == "sleepdisabled" {
                let value = tokens[1].lowercased()
                if value == "1" { return true }
                if value == "0" { return false }
            }
        }
        return nil
    }

    private struct RunResult {
        let status: Int32
        let output: String
    }

    private func run(_ arguments: [String]) -> RunResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1.0) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1.0)
            }
            _ = pipe.fileHandleForReading.readDataToEndOfFile()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return RunResult(status: process.terminationStatus, output: String(data: data, encoding: .utf8) ?? "")
    }
}

/// 假闸文件读写（TestHost 用；不触碰真实 pmset/系统目录）。
public final class FileGateWriter: GateWriting {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func setDisabled(_ on: Bool) -> Bool {
        let text = on ? "1\n" : "0\n"
        do {
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    public func readDisabled() -> Bool? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "1" { return true }
        if trimmed == "0" || trimmed.isEmpty { return false }
        return nil
    }
}

/// 故障注入包装（TestHost `--fail-write` 用）：按目标方向让写失败。
public final class FailableGateWriter: GateWriting {
    public enum FailureMode: String {
        case none
        /// 只让开闸（target=1）失败
        case hold
        /// 只让关闸（target=0）失败
        case release
        case all

        public init?(argument: String) {
            switch argument.lowercased() {
            case "none": self = .none
            case "hold", "on", "1", "enable": self = .hold
            case "release", "off", "0", "disable": self = .release
            case "all", "both", "true": self = .all
            default: return nil
            }
        }
    }

    public let wrapped: GateWriting
    public var failureMode: FailureMode

    public init(wrapping wrapped: GateWriting, failureMode: FailureMode = .none) {
        self.wrapped = wrapped
        self.failureMode = failureMode
    }

    public func setDisabled(_ on: Bool) -> Bool {
        switch (failureMode, on) {
        case (.all, _), (.hold, true), (.release, false):
            return false
        default:
            return wrapped.setDisabled(on)
        }
    }

    public func readDisabled() -> Bool? {
        wrapped.readDisabled()
    }
}
