import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwakeGateService

final class GateDaemonTests: GateTestCase {
    // MARK: 请求处理器（协议 → 账本 → 回复）

    func testProcessorStateHoldReleaseReplyFieldsAndDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        env.ledger.registerConnection(id: 2, pid: 200)
        let processor = makeProcessor(env)

        let initial = send(processor, GateRequest(op: .state, reason: "cli:status"), connection: 1)
        XCTAssertTrue(initial.ok)
        XCTAssertEqual(initial.protocolVersion, 1)
        XCTAssertEqual(initial.serviceVersion, "0.4.0")
        XCTAssertEqual(initial.errorCode, "")
        XCTAssertFalse(initial.leaseHeld)
        XCTAssertEqual(initial.leaseCount, 0)
        XCTAssertFalse(initial.gateOn)
        XCTAssertFalse(initial.gateOwned)
        XCTAssertFalse(initial.desired)
        XCTAssertFalse(initial.gateCleared)

        let hold1 = send(processor, GateRequest(op: .hold, reason: "cli:start"), connection: 1)
        XCTAssertTrue(hold1.ok)
        XCTAssertTrue(hold1.leaseHeld)
        XCTAssertEqual(hold1.leaseCount, 1)
        XCTAssertTrue(hold1.gateOn)
        XCTAssertTrue(hold1.gateOwned)
        XCTAssertTrue(hold1.desired)
        XCTAssertFalse(hold1.gateCleared)
        assertState(env, owned: true, desired: true)

        let hold2 = send(processor, GateRequest(op: .hold, reason: "cli:start"), connection: 2)
        XCTAssertTrue(hold2.ok)
        XCTAssertEqual(hold2.leaseCount, 2)
        XCTAssertTrue(hold2.desired)
        XCTAssertEqual(env.writer.setCalls, [true])

        let state2 = send(processor, GateRequest(op: .state, reason: "status"), connection: 2)
        XCTAssertTrue(state2.leaseHeld)
        XCTAssertEqual(state2.leaseCount, 2)
        XCTAssertTrue(state2.desired)
        XCTAssertTrue(state2.gateOn)

        let release1 = send(processor, GateRequest(op: .release, reason: "menu:stop"), connection: 1)
        XCTAssertTrue(release1.ok)
        XCTAssertFalse(release1.leaseHeld)
        XCTAssertEqual(release1.leaseCount, 1)
        XCTAssertFalse(release1.gateCleared)
        XCTAssertTrue(release1.desired)
        XCTAssertTrue(release1.gateOn)

        let release2 = send(processor, GateRequest(op: .release, reason: "menu:stop"), connection: 2)
        XCTAssertTrue(release2.ok)
        XCTAssertEqual(release2.leaseCount, 0)
        XCTAssertTrue(release2.gateCleared)
        XCTAssertFalse(release2.gateOn)
        XCTAssertFalse(release2.gateOwned)
        XCTAssertFalse(release2.desired)
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.writer.setCalls, [true, false])

        let final = send(processor, GateRequest(op: .state, reason: "status"), connection: 2)
        XCTAssertTrue(final.ok)
        XCTAssertFalse(final.leaseHeld)
        XCTAssertFalse(final.desired)
        XCTAssertFalse(final.gateOn)
    }

    func testProcessorRejectsBadRequestsWithoutChangingState() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        let processor = makeProcessor(env)
        let hold = send(processor, GateRequest(op: .hold, reason: "menu:on"), connection: 1)
        XCTAssertTrue(hold.ok)
        let setCallsAfterHold = env.writer.setCalls

        let malformed = sendRaw(processor, json: "not json", connection: 1)
        XCTAssertFalse(malformed.ok)
        XCTAssertEqual(malformed.errorCode, GateErrorCode.badRequest.rawValue)
        XCTAssertEqual(malformed.message, "malformed")
        XCTAssertEqual(malformed.protocolVersion, 1)
        XCTAssertEqual(malformed.serviceVersion, "0.4.0")
        XCTAssertTrue(malformed.desired, "bad_request reply still carries current desired")
        XCTAssertEqual(malformed.leaseCount, 1)
        XCTAssertFalse(malformed.leaseHeld)

        let missing = sendRaw(processor, json: "{\"protocol_version\":1}", connection: 1)
        XCTAssertEqual(missing.errorCode, "bad_request")

        let empty = sendRaw(processor, json: "{}", connection: 1)
        XCTAssertEqual(empty.errorCode, "bad_request")

        let badOp = sendRaw(processor, json: "{\"protocol_version\":1,\"op\":\"wipe\",\"reason\":\"x\"}", connection: 1)
        XCTAssertFalse(badOp.ok)
        XCTAssertEqual(badOp.errorCode, "bad_request")
        XCTAssertEqual(badOp.message, "unknown_op")

        let longReason = String(repeating: "r", count: 161)
        let tooLongJSON = "{\"protocol_version\":1,\"op\":\"hold\",\"reason\":\"\(longReason)\"}"
        let tooLong = sendRaw(processor, json: tooLongJSON, connection: 1)
        XCTAssertEqual(tooLong.errorCode, "bad_request")
        XCTAssertEqual(tooLong.message, "reason_too_long")

        // 4096 边界：未知字段填充合法；4097 必须 bad_request
        let prefix = "{\"protocol_version\":1,\"op\":\"state\",\"pad\":\""
        let suffix = "\"}"
        let pad4096 = String(repeating: "p", count: 4096 - prefix.utf8.count - suffix.utf8.count)
        let exact = sendRaw(processor, json: prefix + pad4096 + suffix, connection: 1)
        XCTAssertTrue(exact.ok, "exactly 4096-byte request must be accepted")
        let over = sendRaw(processor, json: prefix + pad4096 + "p" + suffix, connection: 1)
        XCTAssertFalse(over.ok)
        XCTAssertEqual(over.errorCode, "bad_request")
        XCTAssertEqual(over.message, "too_large")

        // 160 字符 reason 被接受（仅日志），且日志做单行转义
        let reason160 = String(repeating: "q", count: 160)
        let okLen = sendRaw(processor, json: "{\"protocol_version\":1,\"op\":\"state\",\"reason\":\"\(reason160)\"}", connection: 1)
        XCTAssertTrue(okLen.ok)

        // 未知字段忽略
        let unknownField = sendRaw(processor, json: "{\"protocol_version\":1,\"op\":\"state\",\"future\":{\"nested\":[1,2,3]}}", connection: 1)
        XCTAssertTrue(unknownField.ok)
        XCTAssertTrue(unknownField.leaseHeld)

        XCTAssertEqual(env.writer.setCalls, setCallsAfterHold, "bad requests must not write pmset")
        assertState(env, owned: true, desired: true)
    }

    func testProcessorUnsupportedProtocolRepliesWithOwnVersionAndDesired() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        let processor = makeProcessor(env)
        let hold = send(processor, GateRequest(op: .hold, reason: "menu:on"), connection: 1)
        XCTAssertTrue(hold.ok)

        let reply = send(processor, GateRequest(op: .state, reason: "x", protocolVersion: 2), connection: 1)
        XCTAssertFalse(reply.ok)
        XCTAssertEqual(reply.errorCode, GateErrorCode.unsupportedProtocol.rawValue)
        XCTAssertEqual(reply.protocolVersion, 1)
        XCTAssertEqual(reply.serviceVersion, "0.4.0")
        XCTAssertTrue(reply.desired, "unsupported_protocol reply still carries current desired")
        XCTAssertFalse(reply.leaseHeld)
        XCTAssertEqual(env.ledger.leaseCount, 1)

        // 即使 op 未知，版本检查也先行（让客户端能判 mismatch）
        let newOp = sendRaw(processor, json: "{\"protocol_version\":2,\"op\":\"future_op\"}", connection: 1)
        XCTAssertEqual(newOp.errorCode, "unsupported_protocol")
        XCTAssertEqual(newOp.protocolVersion, 1)
    }

    func testProcessorProtocolVersionOverride() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        let processor = makeProcessor(env, protocolVersion: 2)

        let hold = send(processor, GateRequest(op: .hold, reason: "test:v2", protocolVersion: 2), connection: 1)
        XCTAssertTrue(hold.ok)
        XCTAssertEqual(hold.protocolVersion, 2)
        XCTAssertEqual(hold.serviceVersion, "0.4.0")
        XCTAssertTrue(hold.leaseHeld)
        XCTAssertTrue(hold.desired)

        let v1 = send(processor, GateRequest(op: .state, reason: "test:v1", protocolVersion: 1), connection: 1)
        XCTAssertFalse(v1.ok)
        XCTAssertEqual(v1.errorCode, "unsupported_protocol")
        XCTAssertEqual(v1.protocolVersion, 2)
        XCTAssertEqual(v1.serviceVersion, "0.4.0")
    }

    func testProcessorLogsReasonAsInertText() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        let processor = makeProcessor(env)
        _ = send(processor, GateRequest(op: .hold, reason: "cli:start"), connection: 1)
        _ = send(processor, GateRequest(op: .release, reason: "menu:quit"), connection: 1)
        var text = logText(env)
        XCTAssertTrue(text.contains("hold pid=100 count=1 gate=1 desired=true result=ok reason=cli:start"), text)
        XCTAssertTrue(text.contains("release pid=100 count=0 gate=0 desired=false result=ok reason=menu:quit"), text)
        // 注入式 reason 只做单行转义后进日志，不参与命令构造（pmset 调用序列仍只有 1/0/1）
        _ = send(processor, GateRequest(op: .hold, reason: "x; pmset -a disablesleep 1\nrm -rf /"), connection: 1)
        text = logText(env)
        XCTAssertEqual(env.writer.setCalls, [true, false, true])
        XCTAssertTrue(text.contains("reason=x;_pmset_-a_disablesleep_1_rm_-rf_/"), text)
        XCTAssertEqual(text.split(separator: "\n").count, text.filter { $0 == "\n" }.count, "every log line is single-line")
        assertState(env, owned: true, desired: true)
    }

    func testProcessorRejectsDeadOrUnknownConnection() {
        let env = makeEnvironment()
        _ = env.ledger.reconcile()
        env.ledger.registerConnection(id: 1, pid: 100)
        let processor = makeProcessor(env)
        let unknown = send(processor, GateRequest(op: .hold, reason: "cli:start"), connection: 99)
        XCTAssertFalse(unknown.ok)
        XCTAssertEqual(unknown.errorCode, "bad_request")
        XCTAssertFalse(unknown.leaseHeld)
        XCTAssertEqual(unknown.leaseCount, 0)
        XCTAssertFalse(unknown.desired)
        XCTAssertTrue(env.writer.setCalls.isEmpty)

        let hold = send(processor, GateRequest(op: .hold, reason: "cli:start"), connection: 1)
        XCTAssertTrue(hold.ok)
        _ = env.ledger.disconnect(1)
        let late = send(processor, GateRequest(op: .hold, reason: "cli:start"), connection: 1)
        XCTAssertFalse(late.ok)
        XCTAssertEqual(late.errorCode, "bad_request")
        XCTAssertFalse(late.leaseHeld)
        XCTAssertEqual(late.leaseCount, 0)
        XCTAssertTrue(late.desired, "disconnect keeps desired=true")
        XCTAssertFalse(late.gateOn)
        let lateState = send(processor, GateRequest(op: .state, reason: "status"), connection: 1)
        XCTAssertEqual(lateState.errorCode, "bad_request")
        let lateRelease = send(processor, GateRequest(op: .release, reason: "cli:stop"), connection: 1)
        XCTAssertEqual(lateRelease.errorCode, "bad_request")
        XCTAssertEqual(env.writer.setCalls, [true, false], "late requests must not write pmset")
        assertState(env, owned: false, desired: true)
    }

    // MARK: 守护进程启动失败路径（退出 0 + 日志；不创建 listener）

    private func makeDaemon(
        env: Environment,
        selfHashes: [String] = [String(repeating: "b", count: 40)],
        expectedOverride: String? = nil
    ) -> (daemon: GateDaemon, exitCodes: () -> [Int32]) {
        let box = ExitCodeBox()
        let configuration = GateDaemonConfiguration(
            machServiceName: "com.clamawake.gate.unit.\(UUID().uuidString)",
            pinPath: env.pinPath,
            statePath: env.statePath,
            supportDirectory: env.directory.path,
            logPath: env.logPath,
            enforceOwnership: false,
            protocolVersion: GateProtocol.version,
            serviceVersion: GateProtocol.serviceVersion,
            idleExitSeconds: 0.05,
            maxConnections: GateProtocol.maxConnections,
            gateWriter: env.writer,
            selfCDHashProvider: { selfHashes },
            expectedDaemonCDHash: expectedOverride,
            delegateRequirementCheck: true,
            onExit: { code in box.append(code) },
            now: Date.init
        )
        return (GateDaemon(configuration: configuration), { box.values })
    }

    func testDaemonStartWithoutPinRunsReconcileThenExitsZero() throws {
        let env = makeEnvironment(gateOn: true, prepareState: { $0.saveState(gateOwned: true, desired: true) })
        let (daemon, exitCodes) = makeDaemon(env: env)
        XCTAssertFalse(daemon.start())
        XCTAssertEqual(exitCodes(), [0])
        // 安全态优先：即使 pin 缺失，启动对账也必须先撤闸并保留 desired
        XCTAssertEqual(env.writer.setCalls, [false])
        assertState(env, owned: false, desired: true)
        let text = logText(env)
        XCTAssertTrue(text.contains("start version=0.4.0 protocol=1"))
        XCTAssertTrue(text.contains("reconcile state=owned action=off result=ok desired=kept"))
        XCTAssertTrue(text.contains("pin-invalid reason=missing"))
        XCTAssertFalse(text.contains("self-check"))
    }

    func testDaemonStartInvalidPinExitsZero() throws {
        let env = makeEnvironment()
        var pin = makePin()
        pin.protocolVersion = 2
        try writePin(env, pin: pin)
        let (daemon, exitCodes) = makeDaemon(env: env)
        XCTAssertFalse(daemon.start())
        XCTAssertEqual(exitCodes(), [0])
        XCTAssertTrue(env.writer.setCalls.isEmpty)
        XCTAssertTrue(logText(env).contains("pin-invalid reason=protocol"))
        assertState(env, owned: false, desired: false)
    }

    func testDaemonStartSelfCheckFailureExitsZero() throws {
        let env = makeEnvironment(gateOn: true, prepareState: { $0.saveState(gateOwned: true, desired: true) })
        try writePin(env, pin: makePin())
        // pin.daemon_cdhash = b*40；自身候选 = c*40 → 不匹配
        let (daemon, exitCodes) = makeDaemon(env: env, selfHashes: [String(repeating: "c", count: 40)])
        XCTAssertFalse(daemon.start())
        XCTAssertEqual(exitCodes(), [0])
        XCTAssertEqual(env.writer.setCalls, [false], "reconcile still runs before self-check")
        assertState(env, owned: false, desired: true)
        let text = logText(env)
        XCTAssertTrue(text.contains("self-check-failed"))
        XCTAssertTrue(text.contains("pin-invalid") == false)
        XCTAssertFalse(text.contains("self-check ok"))
    }

    func testDaemonStartSelfCheckUsesInjectedExpectedHash() throws {
        let env = makeEnvironment()
        try writePin(env, pin: makePin())
        // 只有期望 hash 与候选一致才算通过；这里用注入期望 hash 不匹配 pin 来验证注入生效
        let (daemon, exitCodes) = makeDaemon(env: env, selfHashes: [String(repeating: "b", count: 40)], expectedOverride: String(repeating: "c", count: 40))
        XCTAssertFalse(daemon.start())
        XCTAssertEqual(exitCodes(), [0])
        XCTAssertTrue(logText(env).contains("self-check-failed"))
    }

    // MARK: 常量 / pmset / 假闸文件

    func testPMSetConstantsAreFixedAndShellFree() {
        XCTAssertEqual(PMSetRunner.executablePath, "/usr/bin/pmset")
        XCTAssertEqual(PMSetRunner.readArguments, ["-g"])
        XCTAssertEqual(PMSetRunner.enableArguments, ["-a", "disablesleep", "1"])
        XCTAssertEqual(PMSetRunner.disableArguments, ["-a", "disablesleep", "0"])
    }

    func testPMSetOutputParsing() {
        XCTAssertEqual(PMSetRunner.parseSleepDisabled("Current Sleep settings:\n SleepDisabled\t\t1\n"), true)
        XCTAssertEqual(PMSetRunner.parseSleepDisabled(" SleepDisabled\t\t0\n"), false)
        XCTAssertNil(PMSetRunner.parseSleepDisabled(" SleepDisabled\n"))
        XCTAssertNil(PMSetRunner.parseSleepDisabled("No such field\n"))
        XCTAssertNil(PMSetRunner.parseSleepDisabled(""))
        XCTAssertEqual(PMSetRunner.parseSleepDisabled(" sleepdisabled 1\n"), true)
        XCTAssertNil(PMSetRunner.parseSleepDisabled(" SleepDisabled maybe\n"))
    }

    func testFileGateWriterRoundTrip() throws {
        let dir = makeTempDirectory("filegate")
        let url = dir.appendingPathComponent("gate.txt")
        let writer = FileGateWriter(fileURL: url)
        XCTAssertEqual(writer.readDisabled(), false, "missing fake gate file reads as off")
        XCTAssertTrue(writer.setDisabled(true))
        XCTAssertEqual(writer.readDisabled(), true)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "1\n")
        XCTAssertTrue(writer.setDisabled(false))
        XCTAssertEqual(writer.readDisabled(), false)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "0\n")
        try "garbage".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(writer.readDisabled())
    }

    func testFailableGateWriterModes() {
        let dir = makeTempDirectory("failgate")
        let url = dir.appendingPathComponent("gate.txt")
        let base = FileGateWriter(fileURL: url)

        let holdFail = FailableGateWriter(wrapping: base, failureMode: .hold)
        XCTAssertFalse(holdFail.setDisabled(true))
        XCTAssertEqual(holdFail.readDisabled(), false)
        XCTAssertTrue(holdFail.setDisabled(false))

        let releaseFail = FailableGateWriter(wrapping: base, failureMode: .release)
        XCTAssertTrue(releaseFail.setDisabled(true))
        XCTAssertFalse(releaseFail.setDisabled(false))
        XCTAssertEqual(releaseFail.readDisabled(), true)

        let allFail = FailableGateWriter(wrapping: base, failureMode: .all)
        XCTAssertFalse(allFail.setDisabled(false))
        XCTAssertFalse(allFail.setDisabled(true))

        let none = FailableGateWriter(wrapping: base, failureMode: .none)
        XCTAssertTrue(none.setDisabled(false))
        XCTAssertFalse(none.readDisabled() ?? true)

        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "none"), FailableGateWriter.FailureMode.none)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "hold"), .hold)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "1"), .hold)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "on"), .hold)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "release"), .release)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "0"), .release)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "off"), .release)
        XCTAssertEqual(FailableGateWriter.FailureMode(argument: "all"), .all)
        XCTAssertNil(FailableGateWriter.FailureMode(argument: "bogus"))
    }
}

final class ExitCodeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int32] = []
    func append(_ value: Int32) { lock.lock(); storage.append(value); lock.unlock() }
    var values: [Int32] { lock.lock(); defer { lock.unlock() }; return storage }
}
