// swift-tools-version:5.9
// ClamAwake 菜单栏壳 — SwiftPM 包定义（产物经 scripts/build-app.sh 组装为 .app）
import PackageDescription

let package = Package(
    name: "ClamAwake",
    platforms: [.macOS(.v14)],
    targets: [
        // 开关免密 B：共享协议/requirement/路径（App、daemon、测试共用）
        .target(
            name: "ClamAwakeGateCore",
            path: "Sources/ClamAwakeGateCore"
        ),
        // 开关免密 B：租约账本 / 状态存储 / pmset / NSXPC 守护进程（库）
        .target(
            name: "ClamAwakeGateService",
            dependencies: ["ClamAwakeGateCore"],
            path: "Sources/ClamAwakeGateService"
        ),
        // 开关免密 B：生产 root 守护进程入口（只认固定路径，不读环境变量）
        .executableTarget(
            name: "ClamAwakeGate",
            dependencies: ["ClamAwakeGateCore", "ClamAwakeGateService"],
            path: "Sources/ClamAwakeGate"
        ),
        .executableTarget(
            name: "ClamAwake",
            dependencies: ["ClamAwakeGateCore"],
            path: "Sources/ClamAwake"
        ),
        // 开关免密 B：仅测试用的宿主（显式命令行参数；不入 App/DMG）
        .executableTarget(
            name: "ClamAwakeGateTestHost",
            dependencies: ["ClamAwakeGateCore", "ClamAwakeGateService"],
            path: "Sources/ClamAwakeGateTestHost"
        ),
        .testTarget(
            name: "ClamAwakeTests",
            dependencies: ["ClamAwake", "ClamAwakeGateCore", "ClamAwakeGateService"],
            path: "Tests/ClamAwakeTests"
        ),
        .testTarget(
            name: "ClamAwakeGateTests",
            dependencies: ["ClamAwakeGateCore", "ClamAwakeGateService"],
            path: "Tests/ClamAwakeGateTests"
        )
    ]
)
