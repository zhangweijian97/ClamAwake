import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwakeGateService

final class GateLogTests: GateTestCase {
    func testEventFormatHasISO8601PrefixAndKeyValueFields() {
        let env = makeEnvironment(now: { Date(timeIntervalSince1970: 1_790_000_000) })
        let log = GateLog(path: env.logPath, now: { Date(timeIntervalSince1970: 1_790_000_000) })
        log.event("start", ("version", "0.4.0"), ("protocol", "1"))
        let lines = logLines(env)
        XCTAssertEqual(lines.count, 1)
        let line = lines[0]
        XCTAssertEqual(line, "2026-09-21T14:13:20Z start version=0.4.0 protocol=1")
        XCTAssertNotNil(line.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ", options: .regularExpression))
    }

    func testStatusLineMatchesDesignTemplate() {
        let env = makeEnvironment(now: { Date(timeIntervalSince1970: 1_790_000_000) })
        let log = GateLog(path: env.logPath, now: { Date(timeIntervalSince1970: 1_790_000_000) })
        log.status("self-check", "ok")
        XCTAssertEqual(logLines(env), ["2026-09-21T14:13:20Z self-check ok"])
    }

    func testEventsAppendInOrder() {
        let env = makeEnvironment(now: { Date(timeIntervalSince1970: 1_790_000_000) })
        let log = GateLog(path: env.logPath, now: { Date(timeIntervalSince1970: 1_790_000_000) })
        log.event("start", ("version", "0.4.0"), ("protocol", "1"))
        log.event("hold", ("pid", "123"), ("count", "1"), ("gate", "1"), ("desired", "true"), ("result", "ok"))
        log.event("idle-exit")
        let lines = logLines(env)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasSuffix(" start version=0.4.0 protocol=1"))
        XCTAssertTrue(lines[1].hasSuffix(" hold pid=123 count=1 gate=1 desired=true result=ok"))
        XCTAssertTrue(lines[2].hasSuffix(" idle-exit"))
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("2026-09-21T14:13:20Z ") })
    }

    func testValuesAreEscapedToSingleLine() {
        let env = makeEnvironment()
        let log = GateLog(path: env.logPath)
        log.event("bad-request", ("reason", "line1\nline2\twith space\u{0007}"), ("size", "99"))
        let text = logText(env)
        XCTAssertEqual(text.split(separator: "\n").count, 1, "newline in value must be escaped")
        XCTAssertTrue(text.contains("bad-request reason=line1_line2_with_space_ size=99"))
        XCTAssertFalse(text.contains("\u{0007}"))
    }

    func testValueTruncationAndSanitizers() {
        let long = String(repeating: "a", count: 500)
        XCTAssertEqual(GateLog.sanitizeValue(long).count, 200)
        XCTAssertEqual(GateLog.sanitizeValue("cli:start"), "cli:start")
        XCTAssertEqual(GateLog.sanitizeValue("a b"), "a_b")
        XCTAssertEqual(GateLog.sanitizeToken("self-check"), "self-check")
        XCTAssertEqual(GateLog.sanitizeToken("a b"), "a_b")
        XCTAssertEqual(GateLog.sanitizeToken(""), "_")
    }

    func testLogFilePermissionsAndDirectoryCreation() {
        let env = makeEnvironment()
        let nested = env.directory.appendingPathComponent("logs/nested/gate.log").path
        let log = GateLog(path: nested)
        log.event("start", ("version", "0.4.0"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested))
        let filePerms = (try? FileManager.default.attributesOfItem(atPath: nested)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(filePerms & 0o777, 0o644)
        let dirPath = (nested as NSString).deletingLastPathComponent
        let dirPerms = (try? FileManager.default.attributesOfItem(atPath: dirPath)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(dirPerms & 0o777, 0o755)
    }
}
