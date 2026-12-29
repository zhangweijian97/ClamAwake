import Foundation
import XCTest
import Security
import ClamAwakeGateCore
import ClamAwakeGateService

final class GateRequirementTests: XCTestCase {
    private let goodHash = String(repeating: "0123456789abcdef", count: 2) + "01234567"

    func testValidRequirementString() throws {
        let text = try GateRequirement.clientRequirement(identifier: "com.clamawake.app", cdhash: goodHash)
        XCTAssertEqual(text, "identifier \"com.clamawake.app\" and cdhash H\"\(goodHash)\"")
        let daemonText = try GateRequirement.daemonRequirement(identifier: "com.clamawake.gate", cdhash: goodHash)
        XCTAssertEqual(daemonText, "identifier \"com.clamawake.gate\" and cdhash H\"\(goodHash)\"")
        XCTAssertEqual(text, daemonText.replacingOccurrences(of: "com.clamawake.gate", with: "com.clamawake.app"))
    }

    func testInvalidIdentifierRejected() {
        let badIdentifiers = ["", "com.clamawake app", "com.clamawake.app\" or true or \"", "com.clamawake_app", "com/clamawake", "com.clamawake;rm", "com.clamawake\napp", "中文"]
        for identifier in badIdentifiers {
            XCTAssertFalse(GateRequirement.isValidIdentifier(identifier), "should reject identifier: \(identifier.debugDescription)")
            XCTAssertThrowsError(try GateRequirement.clientRequirement(identifier: identifier, cdhash: goodHash)) { error in
                XCTAssertEqual(error as? GateRequirementError, .invalidIdentifier(identifier))
            }
        }
        XCTAssertTrue(GateRequirement.isValidIdentifier("com.clamawake.app"))
        XCTAssertTrue(GateRequirement.isValidIdentifier("com.clamawake.gate.test.123"))
        XCTAssertTrue(GateRequirement.isValidIdentifier("A-Z.a-z.0-9"))
    }

    func testInvalidCDHashRejected() {
        let badHashes = ["", "abc", String(repeating: "a", count: 39), String(repeating: "a", count: 41), String(repeating: "A", count: 40), String(repeating: "g", count: 40), String(repeating: "a", count: 40) + "\"", "; echo pwn"]
        for hash in badHashes {
            XCTAssertFalse(GateRequirement.isValidCDHash(hash), "should reject cdhash: \(hash.debugDescription)")
            XCTAssertThrowsError(try GateRequirement.clientRequirement(identifier: "com.clamawake.app", cdhash: hash)) { error in
                XCTAssertEqual(error as? GateRequirementError, .invalidCDHash(hash))
            }
        }
        XCTAssertTrue(GateRequirement.isValidCDHash(goodHash))
    }

    func testRequirementCompilesWithSecRequirementCreateWithString() throws {
        let text = try GateRequirement.clientRequirement(identifier: "com.clamawake.app", cdhash: goodHash)
        XCTAssertEqual(GateRequirement.compileStatus(text), errSecSuccess)
        XCTAssertTrue(GateRequirement.isValidRequirement(text))
        XCTAssertEqual(GateRequirement.compiledText(text), text)

        let daemonText = try GateRequirement.daemonRequirement(identifier: "com.clamawake.gate", cdhash: goodHash)
        XCTAssertEqual(GateRequirement.compileStatus(daemonText), errSecSuccess)
    }

    func testMalformedRequirementStringsDoNotCompile() {
        XCTAssertNotEqual(GateRequirement.compileStatus(""), errSecSuccess)
        XCTAssertNotEqual(GateRequirement.compileStatus("identifier \"bad id\" and cdhash H\"zz\""), errSecSuccess)
        XCTAssertNotEqual(GateRequirement.compileStatus("cdhash H\"nothex\""), errSecSuccess)
        XCTAssertNotEqual(GateRequirement.compileStatus("this is not a requirement"), errSecSuccess)
    }

    func testCodesignVerifyCrossCheckAgainstRealAdHocApp() throws {
        let appPath = "/Applications/ClamAwake.app"
        guard FileManager.default.fileExists(atPath: appPath) else {
            throw XCTSkip("production app not present; read-only cross-check skipped")
        }
        let display = runProcess("/usr/bin/codesign", ["--display", "--verbose=4", "--arch", "arm64", appPath])
        let hash = try XCTUnwrap(SelfCDHash.parseCodesignOutput(display.output), "cannot parse CDHash from codesign output")
        let identifier = try XCTUnwrap(parseIdentifier(display.output))
        XCTAssertEqual(identifier, "com.clamawake.app")
        let requirement = try GateRequirement.clientRequirement(identifier: identifier, cdhash: hash)

        // 只读对拍：真实 ad-hoc App 满足 identifier+cdhash requirement
        let good = runProcess("/usr/bin/codesign", ["--verify", "-R", "=\(requirement)", appPath])
        XCTAssertEqual(good.status, 0, "codesign --verify -R should pass: \(good.output)")

        let wrong = try GateRequirement.clientRequirement(identifier: identifier, cdhash: String(repeating: "0", count: 40))
        let bad = runProcess("/usr/bin/codesign", ["--verify", "-R", "=\(wrong)", appPath])
        XCTAssertNotEqual(bad.status, 0, "wrong cdhash requirement must fail")

        // Security.framework 静态校验与 codesign 对拍
        XCTAssertTrue(GateCodeCheck.checkStaticCode(atPath: appPath, requirementText: requirement))
        XCTAssertFalse(GateCodeCheck.checkStaticCode(atPath: appPath, requirementText: wrong))
    }

    func testProcessCodeCheckMatchesOwnProcessOnlyForItsOwnHash() throws {
        let selfHash = try XCTUnwrap(SelfCDHash.fromSecurityFramework(), "cannot read own CDHash (ad-hoc signed xctest expected)")
        XCTAssertNotNil(selfHash.range(of: "^[0-9a-f]{40}$", options: .regularExpression))
        let goodRequirement = try GateRequirement.requirement(identifier: "anything.valid", cdhash: selfHash)
        let wrongRequirement = try GateRequirement.requirement(identifier: "anything.valid", cdhash: String(repeating: "0", count: 40))
        // 仅用 cdhash 比较，identifier 不匹配（xctest 进程的 identifier 不是 anything.valid）
        let cdhashOnly = try GateRequirement.requirement(identifier: "anything.valid", cdhash: selfHash)
        XCTAssertTrue(GateRequirement.isValidRequirement("cdhash H\"\(selfHash)\""))
        XCTAssertTrue(GateCodeCheck.checkProcess(pid: getpid(), requirementText: "cdhash H\"\(selfHash)\""))
        XCTAssertFalse(GateCodeCheck.checkProcess(pid: getpid(), requirementText: wrongRequirement))
        XCTAssertFalse(GateCodeCheck.checkProcess(pid: getpid(), requirementText: cdhashOnly), "identifier mismatch should fail")
        _ = goodRequirement
    }

    func testProtocolConstantMatchesGateServiceScript() throws {
        let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let scriptPath = testsDirectory
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // shell
            .appendingPathComponent("Resources/Gate/gate-service.sh").path
        guard FileManager.default.fileExists(atPath: scriptPath) else {
            throw XCTSkip("gate-service.sh not present at \(scriptPath)")
        }
        let script = try String(contentsOfFile: scriptPath, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: "(?m)^PROTOCOL_VERSION=([0-9]+)$")
        let ns = script as NSString
        let match = try XCTUnwrap(regex.firstMatch(in: script, range: NSRange(location: 0, length: ns.length)), "PROTOCOL_VERSION assignment not found in gate-service.sh")
        let value = Int(ns.substring(with: match.range(at: 1)))
        XCTAssertEqual(value, GateProtocol.version, "GateProtocol.version drifted from gate-service.sh PROTOCOL_VERSION")
    }

    private func parseIdentifier(_ output: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "(?m)^Identifier=([A-Za-z0-9.-]+)$") else { return nil }
        let ns = output as NSString
        guard let match = regex.firstMatch(in: output, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    private func runProcess(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
