// ClamAwake 开关免密 B — 生产固定路径与键名常量（root 属主；不随环境变量改变）
// GPL-3.0，见仓库 LICENSE

import Foundation

public enum GatePaths {
    /// LaunchDaemon label / Mach 服务名
    public static let machServiceName = "com.clamawake.gate"
    /// 守护进程安装位（root:wheel 755）
    public static let daemonInstallPath = "/Library/PrivilegedHelperTools/com.clamawake.gate"
    /// LaunchDaemon plist（root:wheel 644）
    public static let plistPath = "/Library/LaunchDaemons/com.clamawake.gate.plist"
    /// pin/state 目录（root:wheel 755）
    public static let supportDirectory = "/Library/Application Support/ClamAwakeGate"
    public static let pinPath = "/Library/Application Support/ClamAwakeGate/pin.plist"
    public static let statePath = "/Library/Application Support/ClamAwakeGate/state.plist"
    /// 日志目录与文件（root:wheel；目录 755、文件 644）
    public static let logDirectory = "/Library/Logs/ClamAwakeGate"
    public static let gateLogPath = "/Library/Logs/ClamAwakeGate/gate.log"
    public static let stdioLogPath = "/Library/Logs/ClamAwakeGate/stdio.log"
    /// 生产客户端 App 标识
    public static let clientIdentifier = "com.clamawake.app"
    /// 生产守护进程签名标识
    public static let daemonIdentifier = "com.clamawake.gate"
    /// 状态/回执文件权限
    public static let supportDirectoryPermissions: Int = 0o755
    public static let logDirectoryPermissions: Int = 0o755
    public static let filePermissions: Int = 0o644

    public enum StateKey {
        public static let gateOwned = "gate_owned"
        public static let desired = "desired"
        public static let updatedAt = "updated_at"
    }

    public enum PinKey {
        public static let protocolVersion = "protocol_version"
        public static let clientIdentifier = "client_identifier"
        public static let clientCDHash = "client_cdhash"
        public static let clientPath = "client_path"
        public static let clientVersion = "client_version"
        public static let daemonIdentifier = "daemon_identifier"
        public static let daemonCDHash = "daemon_cdhash"
        public static let daemonVersion = "daemon_version"
        public static let installedAt = "installed_at"
        public static let installID = "install_id"
        public static let installMode = "install_mode"
    }
}
