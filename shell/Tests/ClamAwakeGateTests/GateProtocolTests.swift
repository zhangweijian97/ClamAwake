import Foundation
import XCTest
import ClamAwakeGateCore

final class GateProtocolTests: XCTestCase {
    func testRequestRoundTripAllOps() throws {
        for op in GateOp.allCases {
            let request = GateRequest(op: op, reason: "cli:test-\(op.rawValue)")
            let data = GateWire.encodeRequest(request)
            let decoded = try GateWire.decodeRequest(data)
            XCTAssertEqual(decoded, request)
            XCTAssertEqual(decoded.protocolVersion, 1)
        }
    }

    func testRequestJSONKeysAreSnakeCase() throws {
        let data = GateWire.encodeRequest(GateRequest(op: .hold, reason: "cli:start"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["protocol_version"] as? Int, 1)
        XCTAssertEqual(object["op"] as? String, "hold")
        XCTAssertEqual(object["reason"] as? String, "cli:start")
        XCTAssertEqual(Set(object.keys), ["protocol_version", "op", "reason"])
    }

    func testReplyRoundTripAllFields() throws {
        let reply = GateReply(
            ok: true,
            errorCode: GateErrorCode.none.rawValue,
            message: "",
            leaseHeld: true,
            leaseCount: 2,
            gateOn: true,
            gateOwned: true,
            desired: true,
            gateCleared: false
        )
        let data = GateWire.encodeReply(reply)
        let decoded = try GateWire.decodeReply(data)
        XCTAssertEqual(decoded, reply)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["protocol_version"] as? Int, 1)
        XCTAssertEqual(object["service_version"] as? String, GateProtocol.serviceVersion)
        XCTAssertEqual(object["ok"] as? Bool, true)
        XCTAssertEqual(object["lease_held"] as? Bool, true)
        XCTAssertEqual(object["lease_count"] as? Int, 2)
        XCTAssertEqual(object["gate_on"] as? Bool, true)
        XCTAssertEqual(object["gate_owned"] as? Bool, true)
        XCTAssertEqual(object["desired"] as? Bool, true)
        XCTAssertEqual(object["gate_cleared"] as? Bool, false)
        XCTAssertEqual(object["error_code"] as? String, "")
    }

    func testErrorReplyRoundTrip() throws {
        let reply = GateReply(ok: false, errorCode: GateErrorCode.gateClearFailed.rawValue, message: "pmset clear failed", leaseHeld: false, leaseCount: 0, gateOn: true, gateOwned: true, desired: false, gateCleared: false)
        let decoded = try GateWire.decodeReply(GateWire.encodeReply(reply))
        XCTAssertEqual(decoded, reply)
        XCTAssertEqual(decoded.error, .gateClearFailed)
        XCTAssertFalse(decoded.ok)
    }

    func testErrorCodeRawValues() {
        XCTAssertEqual(GateErrorCode.none.rawValue, "")
        XCTAssertEqual(GateErrorCode.badRequest.rawValue, "bad_request")
        XCTAssertEqual(GateErrorCode.unsupportedProtocol.rawValue, "unsupported_protocol")
        XCTAssertEqual(GateErrorCode.gateWriteFailed.rawValue, "gate_write_failed")
        XCTAssertEqual(GateErrorCode.gateClearFailed.rawValue, "gate_clear_failed")
        XCTAssertEqual(GateErrorCode.internalError.rawValue, "internal")
        XCTAssertEqual(GateErrorCode(rawValue: "something_new"), nil)
    }

    func testValidationConstants() {
        XCTAssertEqual(GateProtocol.version, 1)
        XCTAssertEqual(GateProtocol.serviceVersion, "0.4.1")
        XCTAssertEqual(GateProtocol.machService, "com.clamawake.gate")
        XCTAssertEqual(GateProtocol.maxRequestBytes, 4096)
        XCTAssertEqual(GateProtocol.maxReasonLength, 160)
        XCTAssertEqual(GateProtocol.recommendedReasonLength, 120)
        XCTAssertEqual(GateProtocol.maxConnections, 16)
        XCTAssertEqual(GateProtocol.idleExitSeconds, 30)
    }

    func testValidRequestsForAllOps() {
        for op in GateOp.allCases {
            let data = GateWire.encodeRequest(GateRequest(op: op, reason: "menu:test"))
            guard case .valid(let request) = GateWire.validateRequest(data) else {
                return XCTFail("expected valid for \(op)")
            }
            XCTAssertEqual(request.op, op)
            XCTAssertEqual(request.reason, "menu:test")
        }
    }

    func testMissingFieldsAreBadRequest() {
        let cases = [
            "{}",
            "{\"op\":\"hold\"}",
            "{\"protocol_version\":1}",
            "{\"protocol_version\":1,\"op\":null}",
            "{\"protocol_version\":1,\"op\":123}",
            "{\"protocol_version\":\"1\",\"op\":\"hold\"}",
            "[]",
            "not json",
            "\"hold\"",
            "null"
        ]
        for json in cases {
            guard case .badRequest = GateWire.validateRequest(Data(json.utf8)) else {
                return XCTFail("expected badRequest for \(json)")
            }
        }
    }

    func testUnknownOpIsBadRequest() {
        let json = "{\"protocol_version\":1,\"op\":\"run_command\",\"reason\":\"x\"}"
        guard case .badRequest(let reason) = GateWire.validateRequest(Data(json.utf8)) else {
            return XCTFail("expected badRequest")
        }
        XCTAssertEqual(reason, "unknown_op")
    }

    func testUnknownFieldsAreIgnored() throws {
        let json = "{\"protocol_version\":1,\"op\":\"hold\",\"reason\":\"menu:on\",\"future_field\":{\"a\":[1,2,3]}}"
        guard case .valid(let request) = GateWire.validateRequest(Data(json.utf8)) else {
            return XCTFail("expected valid")
        }
        XCTAssertEqual(request.op, .hold)
        XCTAssertEqual(request.reason, "menu:on")
    }

    func testReplyUnknownFieldsIgnored() throws {
        let json = "{\"protocol_version\":1,\"service_version\":\"0.4.0\",\"ok\":true,\"error_code\":\"\",\"message\":\"\",\"lease_held\":true,\"lease_count\":1,\"gate_on\":true,\"gate_owned\":true,\"desired\":false,\"gate_cleared\":false,\"future_field\":42}"
        let reply = try GateWire.decodeReply(Data(json.utf8))
        XCTAssertTrue(reply.ok)
        XCTAssertTrue(reply.leaseHeld)
        XCTAssertFalse(reply.desired)
    }

    func testReplyMissingFieldThrows() {
        let json = "{\"protocol_version\":1,\"service_version\":\"0.4.0\",\"ok\":true,\"error_code\":\"\",\"message\":\"\",\"lease_held\":false,\"lease_count\":0,\"gate_on\":false,\"gate_owned\":false,\"gate_cleared\":false}"
        XCTAssertThrowsError(try GateWire.decodeReply(Data(json.utf8)), "missing desired must be an error")
        let missingDesiredButHasAllOthers = json.replacingOccurrences(of: "\"gate_cleared\":false", with: "\"gate_cleared\":false")
        XCTAssertThrowsError(try GateWire.decodeReply(Data(missingDesiredButHasAllOthers.utf8)))
    }

    func testReasonMissingDefaultsEmpty() {
        let json = "{\"protocol_version\":1,\"op\":\"state\"}"
        guard case .valid(let request) = GateWire.validateRequest(Data(json.utf8)) else {
            return XCTFail("expected valid")
        }
        XCTAssertEqual(request.reason, "")
    }

    func testReasonLengthBoundaries() {
        let ok = String(repeating: "a", count: GateProtocol.maxReasonLength)
        let jsonOK = "{\"protocol_version\":1,\"op\":\"hold\",\"reason\":\"\(ok)\"}"
        guard case .valid(let request) = GateWire.validateRequest(Data(jsonOK.utf8)) else {
            return XCTFail("160 chars must be accepted")
        }
        XCTAssertEqual(request.reason.count, 160)

        let tooLong = String(repeating: "a", count: GateProtocol.maxReasonLength + 1)
        let jsonBad = "{\"protocol_version\":1,\"op\":\"hold\",\"reason\":\"\(tooLong)\"}"
        guard case .badRequest(let reason) = GateWire.validateRequest(Data(jsonBad.utf8)) else {
            return XCTFail("161 chars must be badRequest")
        }
        XCTAssertEqual(reason, "reason_too_long")
    }

    func testClientEncodeTruncatesReasonTo120() throws {
        let long = String(repeating: "r", count: 500)
        let data = GateWire.encodeRequest(GateRequest(op: .release, reason: long))
        let decoded = try GateWire.decodeRequest(data)
        XCTAssertEqual(decoded.reason.count, GateProtocol.recommendedReasonLength)
        XCTAssertEqual(decoded.reason, String(repeating: "r", count: 120))
    }

    func testRequestSizeBoundaryIncludingUnknownPadding() {
        // 用未知字段把请求撑到恰好 4096 字节（合法上限），4097 字节必须 bad_request
        let prefix = "{\"protocol_version\":1,\"op\":\"hold\",\"reason\":\"x\",\"pad\":\""
        let suffix = "\"}"
        let pad4096 = String(repeating: "p", count: GateProtocol.maxRequestBytes - prefix.utf8.count - suffix.utf8.count)
        let data4096 = Data((prefix + pad4096 + suffix).utf8)
        XCTAssertEqual(data4096.count, 4096)
        guard case .valid = GateWire.validateRequest(data4096) else {
            return XCTFail("exactly 4096 bytes must be accepted")
        }
        let data4097 = Data((prefix + pad4096 + "p" + suffix).utf8)
        XCTAssertEqual(data4097.count, 4097)
        guard case .badRequest(let reason) = GateWire.validateRequest(data4097) else {
            return XCTFail("4097 bytes must be bad_request")
        }
        XCTAssertEqual(reason, "too_large")
    }

    func testProtocolVersionMismatch() {
        let json = "{\"protocol_version\":2,\"op\":\"state\",\"reason\":\"x\"}"
        guard case .unsupportedProtocol(let clientVersion) = GateWire.validateRequest(Data(json.utf8)) else {
            return XCTFail("expected unsupportedProtocol")
        }
        XCTAssertEqual(clientVersion, 2)
        let zero = "{\"protocol_version\":0,\"op\":\"hold\"}"
        guard case .unsupportedProtocol(let zeroVersion) = GateWire.validateRequest(Data(zero.utf8)) else {
            return XCTFail("expected unsupportedProtocol for 0")
        }
        XCTAssertEqual(zeroVersion, 0)
        // 版本检查优先于 op 校验：新版本用未知 op 也是 unsupported_protocol（客户端才能判 mismatch）
        let newOp = "{\"protocol_version\":2,\"op\":\"future_op\"}"
        guard case .unsupportedProtocol = GateWire.validateRequest(Data(newOp.utf8)) else {
            return XCTFail("version must be checked before op")
        }
    }

    func testExpectedProtocolVersionParameter() {
        let v2 = "{\"protocol_version\":2,\"op\":\"state\"}"
        guard case .valid(let request) = GateWire.validateRequest(Data(v2.utf8), expectedProtocolVersion: 2) else {
            return XCTFail("daemon protocol 2 should accept version 2 requests")
        }
        XCTAssertEqual(request.protocolVersion, 2)
        let v1 = "{\"protocol_version\":1,\"op\":\"state\"}"
        guard case .unsupportedProtocol(let clientVersion) = GateWire.validateRequest(Data(v1.utf8), expectedProtocolVersion: 2) else {
            return XCTFail("daemon protocol 2 must reject version 1")
        }
        XCTAssertEqual(clientVersion, 1)
    }

    func testPathsConstants() {
        XCTAssertEqual(GatePaths.daemonInstallPath, "/Library/PrivilegedHelperTools/com.clamawake.gate")
        XCTAssertEqual(GatePaths.plistPath, "/Library/LaunchDaemons/com.clamawake.gate.plist")
        XCTAssertEqual(GatePaths.supportDirectory, "/Library/Application Support/ClamAwakeGate")
        XCTAssertEqual(GatePaths.pinPath, "/Library/Application Support/ClamAwakeGate/pin.plist")
        XCTAssertEqual(GatePaths.statePath, "/Library/Application Support/ClamAwakeGate/state.plist")
        XCTAssertEqual(GatePaths.gateLogPath, "/Library/Logs/ClamAwakeGate/gate.log")
        XCTAssertEqual(GatePaths.stdioLogPath, "/Library/Logs/ClamAwakeGate/stdio.log")
        XCTAssertEqual(GatePaths.machServiceName, "com.clamawake.gate")
        XCTAssertEqual(GatePaths.clientIdentifier, "com.clamawake.app")
        XCTAssertEqual(GatePaths.daemonIdentifier, "com.clamawake.gate")
        XCTAssertEqual(GatePaths.StateKey.gateOwned, "gate_owned")
        XCTAssertEqual(GatePaths.StateKey.desired, "desired")
        XCTAssertEqual(GatePaths.StateKey.updatedAt, "updated_at")
    }
}
