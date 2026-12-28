import Foundation
// 集成测试专用控制端口客户端：只发命令、不自动拉起 app（生产 CLI 的 status 会自动拉起）
// 端口名读 CLAMAWAKE_TEST_PORT（测试实例与生产实例用不同端口，互不干扰）
let port = ProcessInfo.processInfo.environment["CLAMAWAKE_TEST_PORT"] ?? "com.clamawake.app.control"
let command = CommandLine.arguments.dropFirst().joined(separator: " ")
guard let remote = CFMessagePortCreateRemote(nil, port as CFString) else { exit(3) }
var reply: Unmanaged<CFData>?
let payload = Data(command.utf8) as CFData
let status = CFMessagePortSendRequest(remote, 1, payload, 5, 5,
                                     CFRunLoopMode.defaultMode.rawValue as CFString, &reply)
guard status == kCFMessagePortSuccess, let reply else { exit(4) }
print(String(data: reply.takeRetainedValue() as Data, encoding: .utf8) ?? "")
