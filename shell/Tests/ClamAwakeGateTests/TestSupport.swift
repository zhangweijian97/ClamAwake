// ClamAwake 开关免密 B — Gate 单测公共夹具（临时目录 + 注入 fake writer；不碰真实 pmset/系统目录）
import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwakeGateService

final class FakeGateWriter: GateWriting {
    var gateOn: Bool
    var setCalls: [Bool] = []
    var failAllOn = false
    var failAllOff = false
    var failNextOnCount = 0
    var failNextOffCount = 0
    var failReads = false
    var readOverride: Bool?
    var reads = 0
    /// 每次 setDisabled 进入时回调（用于断言「state 先落盘再 pmset」）
    var onSet: ((Bool) -> Void)?

    init(gateOn: Bool = false) {
        self.gateOn = gateOn
    }

    func setDisabled(_ on: Bool) -> Bool {
        setCalls.append(on)
        onSet?(on)
        if on {
            if failAllOn { return false }
            if failNextOnCount > 0 { failNextOnCount -= 1; return false }
        } else {
            if failAllOff { return false }
            if failNextOffCount > 0 { failNextOffCount -= 1; return false }
        }
        gateOn = on
        return true
    }

    func readDisabled() -> Bool? {
        reads += 1
        if failReads { return nil }
        return readOverride ?? gateOn
    }
}

class GateTestCase: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        for url in tempDirectories {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            try? FileManager.default.removeItem(at: url)
        }
        tempDirectories.removeAll()
        super.tearDown()
    }

    func makeTempDirectory(_ name: String = "gate") -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClamAwakeGateTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        tempDirectories.append(url)
        return url
    }

    struct Environment {
        let directory: URL
        let store: GateStore
        let log: GateLog
        let writer: FakeGateWriter
        let ledger: LeaseLedger
        var statePath: String { store.statePath }
        var pinPath: String { store.pinPath }
        var logPath: String { log.path }
    }

    func makeEnvironment(
        gateOn: Bool = false,
        enforceOwnership: Bool = false,
        now: @escaping () -> Date = Date.init,
        prepareState: ((GateStore) -> Void)? = nil
    ) -> Environment {
        let dir = makeTempDirectory()
        let statePath = dir.appendingPathComponent("state.plist").path
        let pinPath = dir.appendingPathComponent("pin.plist").path
        let logPath = dir.appendingPathComponent("gate.log").path
        let store = GateStore(
            configuration: GateStoreConfiguration(pinPath: pinPath, statePath: statePath, supportDirectory: dir.path, enforceOwnership: enforceOwnership),
            now: now
        )
        let log = GateLog(path: logPath, enforceOwnership: enforceOwnership, now: now)
        let writer = FakeGateWriter(gateOn: gateOn)
        let ledger = LeaseLedger(writer: writer, store: store, log: log)
        if let prepareState { prepareState(store) }
        return Environment(directory: dir, store: store, log: log, writer: writer, ledger: ledger)
    }

    func logLines(_ env: Environment) -> [String] {
        guard let text = try? String(contentsOfFile: env.logPath, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    func logText(_ env: Environment) -> String {
        (try? String(contentsOfFile: env.logPath, encoding: .utf8)) ?? ""
    }

    func stateValues(_ env: Environment) -> (gateOwned: Bool, desired: Bool)? {
        switch env.store.loadState() {
        case .ok(let state, _): return (state.gateOwned, state.desired)
        default: return nil
        }
    }

    func statePlist(_ env: Environment) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: env.statePath),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else { return nil }
        return object
    }

    func writePin(_ env: Environment, pin: Pin) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let data = try encoder.encode(pin)
        try data.write(to: URL(fileURLWithPath: env.pinPath), options: .atomic)
    }

    func makePin(
        clientIdentifier: String = "com.clamawake.app",
        clientCDHash: String = String(repeating: "a", count: 40),
        daemonIdentifier: String = "com.clamawake.gate",
        daemonCDHash: String = String(repeating: "b", count: 40),
        protocolVersion: Int = GateProtocol.version
    ) -> Pin {
        Pin(
            protocolVersion: protocolVersion,
            clientIdentifier: clientIdentifier,
            clientCDHash: clientCDHash,
            clientPath: "/Applications/ClamAwake.app/Contents/MacOS/ClamAwake",
            clientVersion: "0.4.0",
            daemonIdentifier: daemonIdentifier,
            daemonCDHash: daemonCDHash,
            daemonVersion: "0.4.0",
            installedAt: "2026-12-29T00:00:00Z",
            installID: "00000000-0000-0000-0000-000000000000",
            installMode: "install.sh"
        )
    }

    func makeProcessor(_ env: Environment, protocolVersion: Int = GateProtocol.version) -> GateRequestProcessor {
        GateRequestProcessor(ledger: env.ledger, protocolVersion: protocolVersion)
    }

    func send(_ processor: GateRequestProcessor, _ request: GateRequest, connection: Int) -> GateReply {
        let data = GateWire.encodeRequest(request)
        let replyData = processor.process(data, connectionID: connection)
        return try! GateWire.decodeReply(replyData)
    }

    /// 直接发 JSON 文本（用于未知字段/坏 op/协议版本等边界）
    func sendRaw(_ processor: GateRequestProcessor, json: String, connection: Int) -> GateReply {
        let replyData = processor.process(Data(json.utf8), connectionID: connection)
        return try! GateWire.decodeReply(replyData)
    }

    func assertState(_ env: Environment, owned: Bool, desired: Bool, file: StaticString = #filePath, line: UInt = #line) {
        guard let values = stateValues(env) else {
            XCTFail("state.plist unreadable", file: file, line: line)
            return
        }
        XCTAssertEqual(values.gateOwned, owned, "gate_owned", file: file, line: line)
        XCTAssertEqual(values.desired, desired, "desired", file: file, line: line)
    }
}
