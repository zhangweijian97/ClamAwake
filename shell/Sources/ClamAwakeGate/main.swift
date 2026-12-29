// ClamAwake 开关免密 B — 生产 root 守护进程入口（com.clamawake.gate）
// GPL-3.0，见仓库 LICENSE
//
// 只认固定路径与固定配置；不读取任何环境变量、不接受任何命令行参数。
// 启动顺序：root 检查 → 启动对账 → pin/自检 → listener（见 GateDaemon.start）。
// 校验失败/空闲退出 → exit 0；正常运行由 NSXPC listener + CFRunLoop 保持。

import Foundation
import ClamAwakeGateCore
import ClamAwakeGateService

guard geteuid() == 0 else {
    let message = "ClamAwakeGate: must run as root\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(1)
}

let daemon = GateDaemon(configuration: GateDaemonConfiguration.production())
if daemon.start() {
    CFRunLoopRun()
}
exit(0)
