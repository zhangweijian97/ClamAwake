// ClamAwake 菜单栏壳 — 系统级防睡回退执行器（pmset SleepDisabled，管理员授权 osascript）
// GPL-3.0，见仓库 LICENSE
//
// 0.4.0 起：本类缩为回退执行器——服务模式（掌闸服务 ready）的写入全部经 GateController → daemon
// （App 只做 pmset -g 只读读取）；这里保留未安装/不可用/不匹配时的 osascript 密码授权路径
// （行为=0.3.11）、取消识别、以及测试假闸/假文件读数。StatusBarController 不再直接写闸。
//
// 读数：`pmset -g` 无需权限，字段名 SleepDisabled（本机实测格式 " SleepDisabled\t\t1"）。
// 写入：`pmset -a disablesleep 1`（开）/ `0`（关）。
// 测试钩子（全部经 TestEnvironment 双门禁）：CLAMAWAKE_TEST_GATE_FILE 假闸文件；
// CLAMAWAKE_TEST_SLEEP_GUARD=on|off 静态假闸；生产 bundle id 下全部忽略。

import Foundation

final class SleepGuardManager: ObservableObject {
    @Published private(set) var isEnabled: Bool = false
    @Published private(set) var isApplying: Bool = false
    @Published var lastError: String?

    /// 测试假闸（仅 TestEnvironment 生效）：SLEEP_GUARD=on|off 的内存态（回退执行器可改写）。
    private static var fakeGate: Bool? = {
        guard let raw = TestEnvironment.sleepGuardOverride?.lowercased() else { return nil }
        switch raw {
        case "on", "1", "true": return true
        case "off", "0", "false": return false
        default: return nil
        }
    }()

    /// 假闸文件（仅 TestEnvironment 生效）：actualGate 从该文件读（替代 pmset -g）。
    private static var gateFileURL: URL? {
        TestEnvironment.gateFile.map { URL(fileURLWithPath: $0) }
    }

    private static var testSimulationActive: Bool {
        gateFileURL != nil || fakeGate != nil
    }

    func refresh() {
        isEnabled = Self.readSleepDisabled()
    }

    /// 读当前实际闸（服务模式下 = 真实/假闸文件读数；回退模式=真实 pmset/静态假闸）。
    static func readSleepDisabled() -> Bool {
        if let url = gateFileURL { return readGateFile(url) }
        if let fake = fakeGate { return fake }
        return readRealSleepDisabled()
    }

    private static func readGateFile(_ url: URL) -> Bool {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "1" || value == "on" || value == "true"
    }

    private static func readRealSleepDisabled() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return false }
        let text = String(data: data, encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") {
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if tokens.count >= 2, tokens[0].lowercased() == "sleepdisabled" {
                return tokens[1] == "1"
            }
        }
        return false
    }

    /// 开/关系统级防睡（回退路径：会弹管理员授权窗；用户取消 → 报错、状态不变）。
    /// 已是目标值 → no-op；isApplying 中收到新请求 → 记入 pendingTarget，当前写入完成后紧接着执行。
    /// whenDone：本次写入（含接续的 pending 写入）落定后回调——退出前撤闸要等授权结果再退，靠它。
    private var pendingTarget: Bool?
    private var pendingWhenDone: (() -> Void)?

    func setEnabled(_ on: Bool, whenDone: (() -> Void)? = nil) {
        // 测试仿真：假闸文件/静态假闸只改文件或内存态并回调，绝不触发真实授权窗
        if let url = Self.gateFileURL {
            refresh()
            if isEnabled == on { whenDone?(); return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (on ? "1" : "0").write(to: url, atomically: true, encoding: .utf8)
            isEnabled = on
            lastError = nil
            whenDone?()
            return
        }
        if Self.fakeGate != nil {
            refresh()
            if isEnabled == on { whenDone?(); return }
            Self.fakeGate = on
            isEnabled = on
            lastError = nil
            whenDone?()
            return
        }
        if isApplying {
            pendingTarget = on
            if let whenDone { pendingWhenDone = whenDone }
            return
        }
        refresh()
        if isEnabled == on {
            whenDone?()
            return
        }
        isApplying = true
        lastError = nil
        let cmd = on ? "pmset -a disablesleep 1" : "pmset -a disablesleep 0"
        let action = on ? "禁用" : "恢复"
        let script = "do shell script \"\(cmd)\" with administrator privileges"
            + " with prompt \"ClamAwake 需要管理员权限来\(action)系统睡眠设置（pmset）\""
        DispatchQueue.global().async { [weak self] in
            let result = runOSascript(script)
            DispatchQueue.main.async {
                guard let self else {
                    whenDone?()   // app 正在退出：回调照发，别把退出流程挂住
                    return
                }
                self.isApplying = false
                if let message = result.1 { self.lastError = message }
                self.refresh()
                // 主路径（非接续）也要触发本次传入的 whenDone——原实现只读 pendingWhenDone，
                // 直接调用时回调被丢弃（2026-11-22 实测：撤闸成功但 finishStop 不执行，半关闭态）
                let done = self.pendingWhenDone ?? whenDone
                self.pendingWhenDone = nil
                if let pending = self.pendingTarget {
                    self.pendingTarget = nil
                    if self.isEnabled != pending {
                        self.setEnabled(pending, whenDone: done)
                    } else {
                        done?()
                    }
                } else {
                    done?()
                }
            }
        }
    }
}

// GateController 的回退执行器抽象（osascript + 取消识别 + 假闸/实际读数）
extension SleepGuardManager: FallbackGateExecuting {}

/// 返回 (是否成功, 失败时的用户可读信息)
private func runOSascript(_ script: String) -> (Bool, String?) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    p.standardOutput = FileHandle.nullDevice
    let errPipe = Pipe()
    p.standardError = errPipe
    do { try p.run() } catch {
        return (false, "无法启动 osascript：\(error.localizedDescription)")
    }
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if p.terminationStatus == 0 { return (true, nil) }
    let errText = String(data: errData, encoding: .utf8) ?? ""
    if errText.contains("用户已取消") || errText.contains("User canceled")
        || errText.contains("execution error: (-128)") {
        return (false, "已取消：未修改系统睡眠设置")
    }
    return (false, "pmset 修改失败：\(errText.trimmingCharacters(in: .whitespacesAndNewlines))")
}
