// ClamAwake 开关免密 B — 测试用 Gate 宿主（仅测试构建；不入 App/DMG）
// GPL-3.0，见仓库 LICENSE
//
// 用同一个 ClamAwakeGateService 库起测试 Mach 服务 + 假 pmset（假闸文件）；
// 只从显式命令行参数读取测试配置（不读环境变量）。
// 用法：ClamAwakeGateTestHost --service-name <name> --pin <pin.plist> --state-dir <dir>
//        --gate-file <file> --log <gate.log> [--protocol-version N] [--fail-write [mode]]
//        [--idle-seconds N] [--max-connections N] [--self-cdhash <40hex>] [--expected-daemon-cdhash <40hex>]

import Foundation
import ClamAwakeGateCore
import ClamAwakeGateService

func failUsage(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("ClamAwakeGateTestHost: " + message + "\n").utf8))
    FileHandle.standardError.write(Data("usage: ClamAwakeGateTestHost --service-name <name> --pin <pin.plist> --state-dir <dir> --gate-file <file> --log <gate.log> [--protocol-version N] [--fail-write [none|hold|release|all]] [--idle-seconds N] [--max-connections N] [--self-cdhash <40hex>] [--expected-daemon-cdhash <40hex>]\n".utf8))
    exit(2)
}

var serviceName: String?
var pinPath: String?
var stateDir: String?
var gateFile: String?
var logPath: String?
var protocolVersion = GateProtocol.version
var failureMode: FailableGateWriter.FailureMode = .none
var idleSeconds: TimeInterval = GateProtocol.idleExitSeconds
var maxConnections = GateProtocol.maxConnections
var selfCDHashOverride: String?
var expectedCDHashOverride: String?

var index = 0
let arguments = Array(CommandLine.arguments.dropFirst())
func nextValue(_ flag: String) -> String {
    index += 1
    guard index < arguments.count, !arguments[index].hasPrefix("--") else { failUsage("missing value for \(flag)") }
    return arguments[index]
}

while index < arguments.count {
    let argument = arguments[index]
    switch argument {
    case "--service-name": serviceName = nextValue(argument)
    case "--pin": pinPath = nextValue(argument)
    case "--state-dir": stateDir = nextValue(argument)
    case "--gate-file": gateFile = nextValue(argument)
    case "--log": logPath = nextValue(argument)
    case "--protocol-version":
        let raw = nextValue(argument)
        guard let value = Int(raw), value > 0 else { failUsage("invalid --protocol-version: \(raw)") }
        protocolVersion = value
    case "--idle-seconds":
        let raw = nextValue(argument)
        guard let value = Double(raw), value > 0 else { failUsage("invalid --idle-seconds: \(raw)") }
        idleSeconds = value
    case "--max-connections":
        let raw = nextValue(argument)
        guard let value = Int(raw), value > 0 else { failUsage("invalid --max-connections: \(raw)") }
        maxConnections = value
    case "--self-cdhash":
        let raw = nextValue(argument)
        guard GateRequirement.isValidCDHash(raw) else { failUsage("invalid --self-cdhash") }
        selfCDHashOverride = raw
    case "--expected-daemon-cdhash":
        let raw = nextValue(argument)
        guard GateRequirement.isValidCDHash(raw) else { failUsage("invalid --expected-daemon-cdhash") }
        expectedCDHashOverride = raw
    case "--fail-write":
        // 可选值：缺省或后随另一开关 = all；否则 none/hold/release/all/on/off/1/0
        if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
            let raw = arguments[index + 1]
            guard let mode = FailableGateWriter.FailureMode(argument: raw) else { failUsage("invalid --fail-write mode: \(raw)") }
            failureMode = mode
            index += 1
        } else {
            failureMode = .all
        }
    case "--help", "-h":
        failUsage("help")
    default:
        failUsage("unknown argument: \(argument)")
    }
    index += 1
}

guard let serviceName, let pinPath, let stateDir, let gateFile, let logPath else {
    failUsage("missing required argument")
}

let stateDirectoryURL = URL(fileURLWithPath: stateDir, isDirectory: true)
try? FileManager.default.createDirectory(at: stateDirectoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
let gateFileURL = URL(fileURLWithPath: gateFile)
try? FileManager.default.createDirectory(at: gateFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let writer = FailableGateWriter(wrapping: FileGateWriter(fileURL: gateFileURL), failureMode: failureMode)
let selfHashProvider: () -> [String] = {
    if let selfCDHashOverride { return [selfCDHashOverride] }
    return SelfCDHash.availableHashes()
}
let configuration = GateDaemonConfiguration(
    machServiceName: serviceName,
    pinPath: pinPath,
    statePath: stateDirectoryURL.appendingPathComponent("state.plist").path,
    supportDirectory: stateDir,
    logPath: logPath,
    enforceOwnership: false,
    protocolVersion: protocolVersion,
    serviceVersion: GateProtocol.serviceVersion,
    idleExitSeconds: idleSeconds,
    maxConnections: maxConnections,
    gateWriter: writer,
    selfCDHashProvider: selfHashProvider,
    expectedDaemonCDHash: expectedCDHashOverride,
    delegateRequirementCheck: true,
    onExit: { code in exit(code) },
    now: Date.init
)

let daemon = GateDaemon(configuration: configuration)
if daemon.start() {
    print("ClamAwakeGateTestHost ready service=\(serviceName) version=\(GateProtocol.serviceVersion) protocol=\(protocolVersion)")
    fflush(stdout)
    CFRunLoopRun()
}
exit(0)
