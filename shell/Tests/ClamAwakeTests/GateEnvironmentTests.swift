import XCTest
import ClamAwakeGateCore
import ClamAwakeGateService
@testable import ClamAwake

/// 测试环境门禁（§9.2 + 评审 C-1）：全部 CLAMAWAKE_TEST_* 仅当 非生产 bundle id、
/// 代码签名 identifier == bundle id、codeID != 生产 id、且 CLAMAWAKE_TEST_PORT 非空 时生效；
/// symlink/裸路径（bundle id nil）、改 Info.plist 不重签、生产 id → 一律不生效。
final class GateEnvironmentTests: XCTestCase {
    private let prod = "com.clamawake.app"
    private let testID = "com.clamawake.app.e2e.gate"

    func testIsActiveMatrix() {
        // (bundleID, codeID, env) → 期望
        XCTAssertFalse(TestEnvironment.isActive(bundleID: prod, codeID: prod, environment: [:]))
        XCTAssertFalse(TestEnvironment.isActive(bundleID: prod, codeID: prod, environment: ["CLAMAWAKE_TEST_PORT": "p"]))
        XCTAssertFalse(TestEnvironment.isActive(bundleID: prod, codeID: prod, environment: ["CLAMAWAKE_TEST_PORT": ""]))
        XCTAssertFalse(TestEnvironment.isActive(bundleID: testID, codeID: testID, environment: [:]))
        XCTAssertFalse(TestEnvironment.isActive(bundleID: testID, codeID: testID, environment: ["CLAMAWAKE_TEST_PORT": ""]))
        XCTAssertTrue(TestEnvironment.isActive(bundleID: testID, codeID: testID, environment: ["CLAMAWAKE_TEST_PORT": "p"]))
        // 只设了别的测试变量但没 PORT → 不生效
        XCTAssertFalse(TestEnvironment.isActive(bundleID: testID, codeID: testID, environment: ["CLAMAWAKE_TEST_SLEEP_GUARD": "off"]))
    }

    /// 评审 C-1 回归：nil bundle id（symlink/裸路径）与非签名匹配一律不得激活测试钩子。
    func testCodeSigningBindingRegressionCases() {
        let env = ["CLAMAWAKE_TEST_PORT": "p"]
        // 1) symlink/裸路径启动真构建：Bundle.main.bundleIdentifier == nil → 非测试（即使 PORT 已设、codeID 仍是生产）
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: nil, codeID: prod))
        XCTAssertFalse(TestEnvironment.isActive(bundleID: nil, codeID: nil, environment: env))
        // 2) bundleID != codeID（假 Info.plist / 改 bundle id 未重签 / 重签时指定了别的 identifier）→ 非测试
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: testID, codeID: prod))
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: testID, codeID: "some.other.id"))
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: prod, codeID: testID))
        // 3) 生产 id（无论哪一侧）→ 非测试
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: prod, codeID: prod))
        // 4) 测试 id 匹配 + PORT → 激活（e2e 测试副本：改 Info.plist 后默认重签，codeID==bundleID）
        XCTAssertTrue(TestEnvironment.evaluate(port: "p", bundleID: testID, codeID: testID))
        // 5) 其他边界：缺 codeID / 缺 bundleID / 缺 PORT / 空串 / codeID 为生产
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: testID, codeID: nil))
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: nil, codeID: testID))
        XCTAssertFalse(TestEnvironment.evaluate(port: nil, bundleID: testID, codeID: testID))
        XCTAssertFalse(TestEnvironment.evaluate(port: "", bundleID: testID, codeID: testID))
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: testID, codeID: prod))
        // 6) 允许点分隔测试 id；只接受完全相等（不做前缀/包含匹配）
        XCTAssertTrue(TestEnvironment.evaluate(port: "p", bundleID: "com.clamawake.app.e2e.123", codeID: "com.clamawake.app.e2e.123"))
        XCTAssertFalse(TestEnvironment.evaluate(port: "p", bundleID: "com.clamawake.app.e2e", codeID: "com.clamawake.app.e2e.other"))
    }

    func testProductionBundleIgnoresEveryTestHook() {
        var env: [String: String] = [:]
        for key in TestEnvironment.Key.all { env[key] = "value-\(key)" }
        // 生产 bundle id 下（哪怕 codeID 匹配/不匹配）连同 PORT 本身全部忽略
        for key in TestEnvironment.Key.all {
            XCTAssertNil(TestEnvironment.value(key, bundleID: prod, codeID: prod, environment: env),
                         "生产 bundle id 下 \(key) 必须忽略")
            XCTAssertNil(TestEnvironment.value(key, bundleID: prod, codeID: testID, environment: env),
                         "生产 bundle id 下 \(key) 必须忽略（即使 codeID 是测试 id）")
        }
        XCTAssertNil(TestEnvironment.value("CLAMAWAKE_TEST_PORT", bundleID: prod, codeID: prod, environment: env))
        // bundleID != codeID（未重签/伪 Info.plist）→ 全部钩子不生效
        for key in TestEnvironment.Key.all {
            XCTAssertNil(TestEnvironment.value(key, bundleID: testID, codeID: prod, environment: env),
                         "bundleID!=codeID 时 \(key) 不得生效")
        }
        // 测试 id + 匹配 codeID + PORT：逐变量可取（空串按未设）
        let testEnv = env.merging(["CLAMAWAKE_TEST_PORT": "com.clamawake.test.control"]) { _, new in new }
        for key in TestEnvironment.Key.all where key != TestEnvironment.Key.port {
            XCTAssertEqual(TestEnvironment.value(key, bundleID: testID, codeID: testID, environment: testEnv), "value-\(key)", key)
        }
        XCTAssertEqual(TestEnvironment.value(TestEnvironment.Key.port, bundleID: testID, codeID: testID, environment: testEnv),
                       "com.clamawake.test.control")
        // 空值按未设
        XCTAssertNil(TestEnvironment.value(TestEnvironment.Key.gateFile, bundleID: testID, codeID: testID,
                                            environment: ["CLAMAWAKE_TEST_PORT": "p", "CLAMAWAKE_TEST_GATE_FILE": ""]))
    }

    func testTestBundleWithoutPortIgnoresEveryGateHook() {
        for key in TestEnvironment.Key.all where key != TestEnvironment.Key.port {
            let env = [key: "value"]
            XCTAssertNil(TestEnvironment.value(key, bundleID: testID, codeID: testID, environment: env),
                         "没有 TEST_PORT 时 \(key) 不得生效")
        }
    }

    func testHookKeyListAndGateKeysPresent() {
        XCTAssertEqual(TestEnvironment.Key.all.count, 12)
        for key in ["CLAMAWAKE_TEST_GATE_SERVICE", "CLAMAWAKE_TEST_GATE_PIN",
                    "CLAMAWAKE_TEST_GATE_FILE", "CLAMAWAKE_TEST_GATE_CONFIRM",
                    "CLAMAWAKE_TEST_ENGINE_FAKE_RUNNING"] {
            XCTAssertTrue(TestEnvironment.Key.all.contains(key))
        }
        XCTAssertEqual(TestEnvironment.Key.port, "CLAMAWAKE_TEST_PORT")
    }

    /// 源码审计：除 TestEnvironment（GatePolicy.swift）外，禁止任何裸读环境变量。
    func testNoBareEnvironmentReadsOutsideTestEnvironment() throws {
        let fileURL = URL(fileURLWithPath: #filePath)
        let sources = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ClamAwake")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThanOrEqual(files.count, 8)
        var sawGatePolicy = false
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            if file.lastPathComponent == "GatePolicy.swift" {
                sawGatePolicy = true
                XCTAssertTrue(text.contains("ProcessInfo.processInfo.environment"), "TestEnvironment 在 GatePolicy.swift")
                XCTAssertTrue(text.contains("SecCodeCopySelf"), "门禁绑定代码签名身份（C-1）")
                continue
            }
            XCTAssertFalse(text.contains("environment["), "\(file.lastPathComponent) 疑似裸读环境变量")
            XCTAssertFalse(text.contains("ProcessInfo.processInfo.environment"),
                           "\(file.lastPathComponent) 必须经 TestEnvironment")
        }
        XCTAssertTrue(sawGatePolicy)
    }

    /// 生产读取点（active=false）核实：端口/客户端配置/日志目录/引擎路径都走生产值。
    func testDefaultReadersUseProductionValuesWhenGateInactive() throws {
        if TestEnvironment.active { throw XCTSkip("测试进程带了 CLAMAWAKE_TEST_PORT，跳过生产默认读数核对") }
        XCTAssertEqual(ControlChannel.portName, "com.clamawake.app.control")
        let config = GateClientConfiguration.production()
        XCTAssertEqual(config.serviceName, GateProtocol.machService)
        XCTAssertEqual(config.pinPath, GatePaths.pinPath)
        let expectedLog = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ClamAwake/shell.log")
        XCTAssertEqual(ShellEventLog.fileURL.path, expectedLog.path)
        // 裸测试二进制无内置引擎；环境变量覆盖在非测试实例下不生效
        XCTAssertEqual(EngineController.engineURL().path, "/usr/bin/false")
    }

    /// GateServiceClient 配置覆盖：仅 TestEnvironment 生效（pin 路径/服务名）。
    func testClientOverridesOnlyViaTestEnvironment() {
        let prodEnv: [String: String] = [
            "CLAMAWAKE_TEST_PORT": "p",
            "CLAMAWAKE_TEST_GATE_SERVICE": "com.clamawake.gate.test.1",
            "CLAMAWAKE_TEST_GATE_PIN": "/tmp/x/pin.plist",
        ]
        XCTAssertEqual(TestEnvironment.value(TestEnvironment.Key.gateService, bundleID: prod, codeID: prod, environment: prodEnv), nil)
        XCTAssertEqual(TestEnvironment.value(TestEnvironment.Key.gatePin, bundleID: prod, codeID: prod, environment: prodEnv), nil)
        XCTAssertEqual(TestEnvironment.value(TestEnvironment.Key.gateService, bundleID: testID, codeID: prod, environment: prodEnv), nil)
        XCTAssertEqual(TestEnvironment.value(TestEnvironment.Key.gateService, bundleID: testID, codeID: testID, environment: prodEnv),
                       "com.clamawake.gate.test.1")
        XCTAssertEqual(TestEnvironment.value(TestEnvironment.Key.gatePin, bundleID: testID, codeID: testID, environment: prodEnv),
                       "/tmp/x/pin.plist")
    }

    /// C-1 自检：TestEnvironment 取到的代码签名 identifier 与 GateService 的 SecCode 实现一致。
    func testCurrentCodeSigningIdentifierMatchesSecurityFramework() {
        let expected = SelfCDHash.signingIdentifier()
        let actual = TestEnvironment.currentCodeSigningIdentifier()
        if let expected {
            XCTAssertEqual(actual, expected, "kSecCodeInfoIdentifier 读取与 GateService.SelfCDHash 一致")
        } else {
            XCTAssertNil(actual, "取不到签名身份时两者都应 nil（门禁 fail-closed）")
        }
    }

    /// M-3：probe 对 unavailable 做一次短重试（冷启动）；其它状态不重试。
    func testProbeWithRetryRetriesOnlyUnavailableOnce() {
        var calls = 0
        var results: [GateServiceState] = [.unavailable, .ready]
        let restored = GateServiceClient.probeWithRetry(retryDelay: 0) {
            calls += 1
            return results.removeFirst()
        }
        XCTAssertEqual(restored, .ready)
        XCTAssertEqual(calls, 2)

        calls = 0
        let ready = GateServiceClient.probeWithRetry(retryDelay: 0) { calls += 1; return .ready }
        XCTAssertEqual(ready, .ready)
        XCTAssertEqual(calls, 1, "ready 不重试")

        calls = 0
        let mismatch = GateServiceClient.probeWithRetry(retryDelay: 0) { calls += 1; return .mismatch }
        XCTAssertEqual(mismatch, .mismatch)
        XCTAssertEqual(calls, 1, "mismatch 不重试")

        calls = 0
        results = [.unavailable, .unavailable]
        let stillDown = GateServiceClient.probeWithRetry(retryDelay: 0) {
            calls += 1
            return results.removeFirst()
        }
        XCTAssertEqual(stillDown, .unavailable)
        XCTAssertEqual(calls, 2, "只重试一次（总两拍）")
    }
}
