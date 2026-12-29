import Foundation
import XCTest
import ClamAwakeGateCore
@testable import ClamAwakeGateService

/// 实证：NSXPCListener.setConnectionCodeSigningRequirement 对本机 ad-hoc 签名进程真实生效。
/// 用匿名 listener + 同进程 NSXPCConnection 验证：匹配 requirement 的客户端通过并收到回复；
/// 不匹配（错误 cdhash）的客户端在内核层被拒（连接失效/无回复）。
final class GateXPCRequirementTests: XCTestCase {
    private final class EchoHandler: NSObject, ClamAwakeGateXPC {
        func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void) {
            reply(request)
        }
    }

    private final class EchoDelegate: NSObject, NSXPCListenerDelegate {
        let handler = EchoHandler()
        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            connection.exportedInterface = NSXPCInterface(with: ClamAwakeGateXPC.self)
            connection.exportedObject = handler
            connection.resume()
            return true
        }
    }

    func testListenerRequirementAcceptsMatchingAdHocClientAndRejectsWrongCDHash() throws {
        guard let identifier = SelfCDHash.signingIdentifier(), GateRequirement.isValidIdentifier(identifier),
              let cdhash = SelfCDHash.fromSecurityFramework(), GateRequirement.isValidCDHash(cdhash) else {
            throw XCTSkip("test process has no usable ad-hoc signing identity")
        }
        let goodRequirement = try GateRequirement.requirement(identifier: identifier, cdhash: cdhash)
        let wrongRequirement = try GateRequirement.requirement(identifier: identifier, cdhash: String(repeating: "0", count: 40))

        // 1) 正确 requirement：接受并收到回复
        let goodListen = makeListener(requirement: goodRequirement)
        defer { goodListen.listener.invalidate() }
        let goodClient = self.makeClient(endpoint: goodListen.listener.endpoint)
        let replyExpectation = expectation(description: "reply for matching client")
        let goodProxy = goodClient.remoteObjectProxyWithErrorHandler { error in
            XCTFail("matching client got proxy error: \(error)")
            replyExpectation.fulfill()
        } as? ClamAwakeGateXPC
        let requestData = GateWire.encodeRequest(GateRequest(op: .state, reason: "xpc-test"))
        goodProxy?.perform(requestData) { data in
            // EchoHandler 原样回显请求字节：相等即证明 NSXPC Data 编解码与消息送达
            XCTAssertEqual(data, requestData)
            replyExpectation.fulfill()
        }
        wait(for: [replyExpectation], timeout: 5)
        goodClient.invalidate()

        // 2) 错误 cdhash requirement：连接被拒（无回复；error 或 invalidation 回调到达）
        let badListen = makeListener(requirement: wrongRequirement)
        defer { badListen.listener.invalidate() }
        let badClient = self.makeClient(endpoint: badListen.listener.endpoint)
        let rejected = expectation(description: "wrong-cdhash client rejected")
        let noReply = expectation(description: "wrong-cdhash client receives no reply")
        noReply.isInverted = true
        var rejectedFulfilled = false
        let fulfillOnce = {
            if !rejectedFulfilled { rejectedFulfilled = true; rejected.fulfill() }
        }
        let badProxy = badClient.remoteObjectProxyWithErrorHandler { _ in fulfillOnce() } as? ClamAwakeGateXPC
        badClient.invalidationHandler = { fulfillOnce() }
        badClient.interruptionHandler = { fulfillOnce() }
        badProxy?.perform(requestData) { _ in noReply.fulfill() }
        wait(for: [rejected], timeout: 5)
        wait(for: [noReply], timeout: 0.5)
        badClient.invalidate()
    }

    private func makeListener(requirement: String) -> (listener: NSXPCListener, delegate: EchoDelegate) {
        let delegate = EchoDelegate()
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.resume()
        return (listener, delegate)
    }

    private func makeClient(endpoint: NSXPCListenerEndpoint) -> NSXPCConnection {
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: ClamAwakeGateXPC.self)
        connection.resume()
        return connection
    }
}
