// ClamAwake 开关免密 B — 集成测试用独立 XPC 客户端（未钉客户端身份拒绝场景）
// GPL-3.0，见仓库 LICENSE
//
// 与 App 无共享代码：独立声明同名 @objc 协议，直接向测试 Mach 服务发 GateRequest JSON。
// 用于场景 12（未钉客户端）：不设客户端侧 daemon requirement，身份由测试 host 的 listener/delegate 判定。
// 用法：gate-xpc-probe --service <name> --op state|hold|release [--reason <text>] [--timeout 秒] [--privileged]
// 输出：reply=<json> 退出 0；error=<...>/timeout 退出 3；用法错误退出 2。
import Foundation

@objc protocol ClamAwakeGateXPC {
    func perform(_ request: Data, withReply reply: @escaping @Sendable (Data) -> Void)
}

var service = ""
var op = "state"
var reason = "e2e-unpinned-probe"
var timeout: Double = 2.0
var usePrivileged = false

var idx = 1
let args = CommandLine.arguments
func value(_ flag: String) -> String? {
    guard idx + 1 < args.count else { return nil }
    idx += 1
    return args[idx]
}
while idx < args.count {
    switch args[idx] {
    case "--service": service = value("--service") ?? ""
    case "--op": op = value("--op") ?? "state"
    case "--reason": reason = value("--reason") ?? reason
    case "--timeout": timeout = Double(value("--timeout") ?? "2") ?? 2.0
    case "--privileged": usePrivileged = true
    default:
        FileHandle.standardError.write(Data("unknown argument: \(args[idx])\n".utf8))
        exit(2)
    }
    idx += 1
}
guard !service.isEmpty, ["state", "hold", "release"].contains(op) else {
    FileHandle.standardError.write(Data("usage: gate-xpc-probe --service <name> --op state|hold|release [--reason text] [--timeout secs] [--privileged]\n".utf8))
    exit(2)
}

let lock = NSLock()
var finished = false
var replied = false
let sem = DispatchSemaphore(value: 0)
func finish() {
    lock.lock()
    if finished { lock.unlock(); return }
    finished = true
    lock.unlock()
    sem.signal()
}

let connection = NSXPCConnection(machServiceName: service, options: usePrivileged ? [.privileged] : [])
connection.remoteObjectInterface = NSXPCInterface(with: ClamAwakeGateXPC.self)
connection.activate()
guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
    FileHandle.standardError.write(Data("error=\(error)\n".utf8))
    finish()
}) as? ClamAwakeGateXPC else {
    FileHandle.standardError.write(Data("error=no-proxy\n".utf8))
    exit(3)
}
let requestObject: [String: Any] = ["protocol_version": 1, "op": op, "reason": reason]
let requestData = (try? JSONSerialization.data(withJSONObject: requestObject)) ?? Data()
proxy.perform(requestData) { data in
    let text = String(data: data, encoding: .utf8) ?? ""
    print("reply=\(text)")
    fflush(stdout)
    lock.lock(); replied = true; lock.unlock()
    finish()
}
if sem.wait(timeout: .now() + timeout) == .timedOut {
    FileHandle.standardError.write(Data("error=timeout\n".utf8))
    connection.invalidate()
    exit(3)
}
connection.invalidate()
lock.lock(); let gotReply = replied; lock.unlock()
exit(gotReply ? 0 : 3)