import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwakeGateService

final class GateStoreTests: GateTestCase {
    private let fixedDate = Date(timeIntervalSince1970: 1_790_000_000)

    // MARK: Pin

    func testPinRoundTripAndValidation() throws {
        let env = makeEnvironment()
        let pin = makePin()
        try writePin(env, pin: pin)
        guard case .ok(let loaded) = env.store.loadPin() else {
            return XCTFail("expected valid pin")
        }
        XCTAssertEqual(loaded, pin)
        XCTAssertNil(loaded.validationFailure())
        XCTAssertEqual(loaded.clientRequirement, "identifier \"com.clamawake.app\" and cdhash H\"\(String(repeating: "a", count: 40))\"")
    }

    func testPinMissing() {
        let env = makeEnvironment()
        XCTAssertEqual(env.store.loadPin(), .missing)
    }

    func testPinWrittenInGateServiceScriptXMLFormatLoads() throws {
        let env = makeEnvironment()
        let hashA = String(repeating: "a", count: 40)
        let hashB = String(repeating: "b", count: 40)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        	<key>protocol_version</key>
        	<integer>1</integer>
        	<key>client_identifier</key>
        	<string>com.clamawake.app</string>
        	<key>client_cdhash</key>
        	<string>\(hashA)</string>
        	<key>client_path</key>
        	<string>/Applications/ClamAwake.app/Contents/MacOS/ClamAwake</string>
        	<key>client_version</key>
        	<string>0.4.0</string>
        	<key>daemon_identifier</key>
        	<string>com.clamawake.gate</string>
        	<key>daemon_cdhash</key>
        	<string>\(hashB)</string>
        	<key>daemon_version</key>
        	<string>0.4.0</string>
        	<key>installed_at</key>
        	<string>2026-12-29T03:23:06Z</string>
        	<key>install_id</key>
        	<string>11111111-2222-3333-4444-555555555555</string>
        	<key>install_mode</key>
        	<string>install.sh</string>
        </dict>
        </plist>
        """
        try xml.write(toFile: env.pinPath, atomically: true, encoding: .utf8)
        guard case .ok(let pin) = env.store.loadPin() else { return XCTFail("script pin must load") }
        XCTAssertEqual(pin.clientIdentifier, "com.clamawake.app")
        XCTAssertEqual(pin.clientCDHash, hashA)
        XCTAssertEqual(pin.daemonIdentifier, "com.clamawake.gate")
        XCTAssertEqual(pin.daemonCDHash, hashB)
        XCTAssertEqual(pin.installMode, "install.sh")
        XCTAssertEqual(pin.clientVersion, "0.4.0")
    }

    func testPinMinimalRequiredFieldsLoad() throws {
        let env = makeEnvironment()
        let dict: [String: Any] = [
            "protocol_version": 1,
            "client_identifier": "com.clamawake.app",
            "client_cdhash": String(repeating: "a", count: 40),
            "daemon_identifier": "com.clamawake.gate",
            "daemon_cdhash": String(repeating: "b", count: 40)
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: env.pinPath))
        guard case .ok(let pin) = env.store.loadPin() else { return XCTFail("minimal pin must load") }
        XCTAssertNil(pin.clientPath)
        XCTAssertNil(pin.installedAt)
    }

    func testPinValidationRejections() throws {
        let env = makeEnvironment()
        var pin = makePin(); pin.protocolVersion = 2
        try writePin(env, pin: pin)
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "protocol"))

        pin = makePin(); pin.clientIdentifier = "bad id"
        try writePin(env, pin: pin)
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "client-identifier"))

        pin = makePin(); pin.clientCDHash = "ABC"
        try writePin(env, pin: pin)
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "client-cdhash"))

        pin = makePin(); pin.daemonIdentifier = ""
        try writePin(env, pin: pin)
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "daemon-identifier"))

        pin = makePin(); pin.daemonCDHash = String(repeating: "A", count: 40)
        try writePin(env, pin: pin)
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "daemon-cdhash"))
    }

    func testPinCorruptAndMissingRequiredFields() throws {
        let env = makeEnvironment()
        try "not a plist".write(toFile: env.pinPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "decode"))

        let dict: [String: Any] = ["protocol_version": 1, "client_identifier": "com.clamawake.app"]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: env.pinPath))
        XCTAssertEqual(env.store.loadPin(), .invalid(reason: "decode"))
    }

    // MARK: State 读写

    func testSaveStateWritesExpectedPlistKeysAndPermissions() throws {
        let env = makeEnvironment(now: { self.fixedDate })
        XCTAssertTrue(env.store.saveState(gateOwned: true, desired: false))
        let plist = try XCTUnwrap(statePlist(env))
        XCTAssertEqual(plist["gate_owned"] as? Bool, true)
        XCTAssertEqual(plist["desired"] as? Bool, false)
        let updatedAt = try XCTUnwrap(plist["updated_at"] as? String)
        XCTAssertEqual(updatedAt, "2026-09-21T14:13:20Z")
        XCTAssertEqual(Set(plist.keys), ["gate_owned", "desired", "updated_at"])

        let filePerms = (try FileManager.default.attributesOfItem(atPath: env.statePath)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(filePerms & 0o777, 0o644)
        let dirPerms = (try FileManager.default.attributesOfItem(atPath: env.directory.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(dirPerms & 0o777, 0o755)

        guard case .ok(let state, let legacy) = env.store.loadState() else { return XCTFail("state unreadable") }
        XCTAssertEqual(state.gateOwned, true)
        XCTAssertEqual(state.desired, false)
        XCTAssertEqual(state.updatedAt, self.fixedDate)
        XCTAssertFalse(legacy)
    }

    func testSaveStateOverwriteIsAtomicAndLeavesNoTempFiles() throws {
        let env = makeEnvironment(now: { self.fixedDate })
        XCTAssertTrue(env.store.saveState(gateOwned: false, desired: true))
        XCTAssertTrue(env.store.saveState(gateOwned: true, desired: true))
        XCTAssertTrue(env.store.saveState(gateOwned: false, desired: false))
        let files = try FileManager.default.contentsOfDirectory(atPath: env.directory.path)
        XCTAssertFalse(files.contains(where: { $0.contains(".tmp.") }), "temp files leaked: \(files)")
        assertState(env, owned: false, desired: false)
    }

    func testSaveStateCreatesMissingDirectories() {
        let root = makeTempDirectory()
        let nested = root.appendingPathComponent("a/b/c", isDirectory: true)
        let store = GateStore(configuration: GateStoreConfiguration(
            pinPath: nested.appendingPathComponent("pin.plist").path,
            statePath: nested.appendingPathComponent("state.plist").path,
            supportDirectory: nested.path,
            enforceOwnership: false
        ))
        XCTAssertTrue(store.saveState(gateOwned: false, desired: true))
        guard case .ok(let state, _) = store.loadState() else { return XCTFail("state unreadable") }
        XCTAssertEqual(state.desired, true)
        let dirPerms = (try? FileManager.default.attributesOfItem(atPath: nested.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(dirPerms & 0o777, 0o755)
    }

    func testLoadStateMissing() {
        let env = makeEnvironment()
        XCTAssertEqual(env.store.loadState(), .missing)
    }

    func testLoadStateCorruptVariants() throws {
        let env = makeEnvironment()
        try "garbage".write(toFile: env.statePath, atomically: true, encoding: .utf8)
        guard case .corrupt = env.store.loadState() else { return XCTFail("garbage must be corrupt") }

        // 缺 gate_owned
        try writeRawState(env, ["desired": true, "updated_at": "2026-12-29T00:00:00Z"])
        guard case .corrupt(let reason) = env.store.loadState() else { return XCTFail("missing gate_owned must be corrupt") }
        XCTAssertEqual(reason, "missing-gate-owned")

        // gate_owned 类型错
        try writeRawState(env, ["gate_owned": "yes", "desired": true])
        guard case .corrupt = env.store.loadState() else { return XCTFail("wrong gate_owned type must be corrupt") }

        // desired 类型错
        try writeRawState(env, ["gate_owned": false, "desired": "yes"])
        guard case .corrupt = env.store.loadState() else { return XCTFail("wrong desired type must be corrupt") }

        // updated_at 类型错
        try writeRawState(env, ["gate_owned": false, "desired": false, "updated_at": 12345])
        guard case .corrupt = env.store.loadState() else { return XCTFail("wrong updated_at type must be corrupt") }
    }

    func testLegacyStateWithoutDesiredDefaultsFalse() throws {
        let env = makeEnvironment()
        try writeRawState(env, ["gate_owned": false, "updated_at": "2026-12-29T00:00:00Z"])
        guard case .ok(let state, let legacy) = env.store.loadState() else { return XCTFail("legacy state must load") }
        XCTAssertEqual(state.gateOwned, false)
        XCTAssertEqual(state.desired, false)
        XCTAssertTrue(legacy)
    }

    func testUpdatedAtAcceptsDateAndISO8601Variants() throws {
        let env = makeEnvironment()
        try writeRawState(env, ["gate_owned": true, "desired": true, "updated_at": fixedDate])
        guard case .ok(let state1, _) = env.store.loadState() else { return XCTFail("plist Date must load") }
        XCTAssertEqual(state1.updatedAt, fixedDate)

        try writeRawState(env, ["gate_owned": true, "desired": true, "updated_at": "2026-12-29T11:23:06+08:00"])
        guard case .ok(let state2, _) = env.store.loadState() else { return XCTFail("offset ISO string must load") }
        XCTAssertEqual(state2.updatedAt, Date(timeIntervalSince1970: 1_798_514_586))

        try writeRawState(env, ["gate_owned": false, "desired": true, "updated_at": "2026-12-29T03:23:06.500Z"])
        guard case .ok(let state3, _) = env.store.loadState() else { return XCTFail("fractional ISO string must load") }
        XCTAssertEqual(state3.updatedAt.timeIntervalSince1970, 1_798_514_586.5, accuracy: 0.001)
    }

    // MARK: 启动对账

    func testReconcileMissingCreatesStateWithoutTouchingGate() {
        let env = makeEnvironment(gateOn: true)
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .clean)
        XCTAssertTrue(outcome.succeeded)
        XCTAssertTrue(env.writer.setCalls.isEmpty, "missing state must not touch external pmset gate")
        assertState(env, owned: false, desired: false)
        XCTAssertTrue(logText(env).contains("reconcile state=clean action=none result=ok desired=kept"))
    }

    func testReconcileCleanOwnedFalseKeepsDesiredAndDoesNotWritePmset() {
        let env = makeEnvironment(prepareState: { $0.saveState(gateOwned: false, desired: true) })
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .clean)
        XCTAssertTrue(outcome.succeeded)
        XCTAssertTrue(env.writer.setCalls.isEmpty)
        assertState(env, owned: false, desired: true)
        XCTAssertTrue(env.ledger.desired)
    }

    func testReconcileLegacyStateNormalizesDesiredFalse() throws {
        let env = makeEnvironment()
        try writeRawState(env, ["gate_owned": false, "updated_at": "2026-12-29T00:00:00Z"])
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .clean)
        XCTAssertTrue(env.writer.setCalls.isEmpty)
        assertState(env, owned: false, desired: false)
        let plist = try XCTUnwrap(statePlist(env))
        XCTAssertEqual(plist["desired"] as? Bool, false, "legacy state must be rewritten with desired=false")
    }

    func testReconcileOwnedClearsGateKeepsDesired() {
        let env = makeEnvironment(gateOn: true, prepareState: { $0.saveState(gateOwned: true, desired: true) })
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .owned)
        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(env.writer.setCalls, [false])
        assertState(env, owned: false, desired: true)
        XCTAssertEqual(env.ledger.gateOwned, false)
        XCTAssertEqual(env.ledger.desired, true)
        XCTAssertTrue(logText(env).contains("reconcile state=owned action=off result=ok desired=kept"))
        XCTAssertTrue(logText(env).contains("pmset-write target=0 ok=true"))
    }

    func testReconcileOwnedFailureKeepsOwnedAndDesired() {
        let env = makeEnvironment(gateOn: true, prepareState: { $0.saveState(gateOwned: true, desired: true) })
        env.writer.failAllOff = true
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .owned)
        XCTAssertFalse(outcome.succeeded)
        XCTAssertEqual(env.writer.setCalls, [false])
        assertState(env, owned: true, desired: true)
        XCTAssertEqual(env.ledger.gateOwned, true)
        XCTAssertEqual(env.ledger.desired, true)
        XCTAssertTrue(logText(env).contains("reconcile state=owned action=off result=failed desired=kept"))
        XCTAssertTrue(logText(env).contains("reconcile-failed"))

        // 下次启动/重试可清掉
        env.writer.failAllOff = false
        let retry = env.ledger.reconcile()
        XCTAssertTrue(retry.succeeded)
        assertState(env, owned: false, desired: true)
        XCTAssertEqual(env.writer.setCalls, [false, false])
    }

    func testReconcileCorruptStateTurnsGateOffAndDesiredFalse() throws {
        let env = makeEnvironment(gateOn: true)
        try "corrupted!".write(toFile: env.statePath, atomically: true, encoding: .utf8)
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .corrupt)
        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(env.writer.setCalls, [false], "corrupt state must assume owned and turn gate off")
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.ledger.gateOwned, false)
        XCTAssertEqual(env.ledger.desired, false)
        XCTAssertTrue(logText(env).contains("reconcile state=corrupt action=off result=ok desired=false"))
    }

    func testReconcileCorruptStateFailureKeepsOwnedForRetry() throws {
        let env = makeEnvironment(gateOn: true)
        env.writer.failAllOff = true
        try "corrupted!".write(toFile: env.statePath, atomically: true, encoding: .utf8)
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .corrupt)
        XCTAssertFalse(outcome.succeeded)
        assertState(env, owned: true, desired: false)
        XCTAssertEqual(env.ledger.gateOwned, true)
        XCTAssertTrue(logText(env).contains("reconcile state=corrupt action=off result=failed desired=false"))
        XCTAssertTrue(logText(env).contains("reconcile-failed"))

        env.writer.failAllOff = false
        let retry = env.ledger.reconcile()
        XCTAssertTrue(retry.succeeded)
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.writer.setCalls, [false, false])
    }

    func testReconcileMissingWithCorruptDesiredTypeHandledAsCorrupt() throws {
        let env = makeEnvironment(gateOn: true)
        try writeRawState(env, ["gate_owned": false, "desired": "maybe"])
        let outcome = env.ledger.reconcile()
        XCTAssertEqual(outcome.state, .corrupt)
        assertState(env, owned: false, desired: false)
        XCTAssertEqual(env.writer.setCalls, [false])
    }

    // MARK: 自身 CDHash 自检

    func testSelfCheckInjection() {
        XCTAssertTrue(SelfCheck.passes(expected: "abc", candidates: ["abc", "def"]))
        XCTAssertFalse(SelfCheck.passes(expected: "abc", candidates: ["def"]))
        XCTAssertFalse(SelfCheck.passes(expected: "abc", candidates: []))
        XCTAssertFalse(SelfCheck.passes(expected: nil, candidates: ["abc"]))
        XCTAssertFalse(SelfCheck.passes(expected: "", candidates: [""]))
    }

    func testParseCodesignOutput() {
        let output = "Identifier=com.clamawake.gate\nCodeDirectory v=20400 size=579 flags=0x10002(adhoc,runtime)\nCDHash=57f6593a52eeff7f76fc9f6c3a5fcb0356c554d7\nTeamIdentifier=not set"
        XCTAssertEqual(SelfCDHash.parseCodesignOutput(output), "57f6593a52eeff7f76fc9f6c3a5fcb0356c554d7")
        XCTAssertNil(SelfCDHash.parseCodesignOutput("no hash here"))
        XCTAssertNil(SelfCDHash.parseCodesignOutput("CDHash=short"))
        XCTAssertNil(SelfCDHash.parseCodesignOutput("CDHash=57F6593A52EEFF7F76FC9F6C3A5FCB0356C554D7"))
    }

    func testSelfCDHashFromSecurityAndCodesign() throws {
        guard let securityHash = SelfCDHash.fromSecurityFramework() else {
            throw XCTSkip("Security framework could not read own CDHash in this environment")
        }
        XCTAssertTrue(GateRequirement.isValidCDHash(securityHash), "security hash must be 40 lowercase hex: \(securityHash)")
        let all = SelfCDHash.availableHashes()
        XCTAssertTrue(all.contains(securityHash), "availableHashes must include Security hash: \(all)")
        XCTAssertEqual(SelfCDHash.current(), all.first)
        XCTAssertNotNil(SelfCDHash.current())

        // codesign 解析退路（只读已知系统二进制）
        let fallback = SelfCDHash.fromCodesign(executablePath: "/usr/bin/pmset", architecture: "arm64")
        if let fallback {
            XCTAssertTrue(GateRequirement.isValidCDHash(fallback))
        }
    }

    // MARK: helpers

    private func writeRawState(_ env: Environment, _ dictionary: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0)
        try data.write(to: URL(fileURLWithPath: env.statePath), options: .atomic)
    }
}
