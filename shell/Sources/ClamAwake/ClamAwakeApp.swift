// ClamAwake 菜单栏壳 — 主界面（NSStatusItem + NSMenu）
// GPL-3.0，见仓库 LICENSE
//
// 为什么不用 SwiftUI MenuBarExtra：MenuBarExtra 把左键和右键都接到「开菜单」，
// 没有挂右键行为的入口；右键直连开关需要自己分流鼠标事件的 NSStatusItem。
//
// 鼠标语义（0.3.4）：左键单击 = 打开菜单（内容与原 SwiftUI 菜单一致）；
// 右键单击 = 直接切换保活（隐藏快捷键，不进菜单）。
//
// 菜单结构：状态段（含电源护栏）→ 保活开关 → 档位（插电/电池）→ 开机自启 → 退出。
// 状态持久化：保活开着时退出 app（例如合盖前误退），下次启动自动恢复保活（resumeKeepAliveOnLaunch）。
// 托盘图标四态：护栏警示 = exclamationmark.triangle（保活中+电池+插电档），保活中 = bolt.circle.fill（实心），
// 启动中 = bolt.circle（空心），未保活 = zzz（一眼可辨状态）。

import AppKit
import Combine
import IOKit.ps

/// 保活档位：插电档=保活只靠虚拟屏+断言（零密码）；电池档=保活时加 pmset 禁睡（进入 running 补闸、
/// 保活停/失败撤闸，各弹一次授权；闸已在=免弹）。电池合盖走硬件事件路径，断言与虚拟屏均挡不住
/// （2026-11-21 实测），唯 pmset 全覆盖。
enum KeepAliveMode: String {
    case plugged
    case battery
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signalSources: [DispatchSourceSignal] = []
    private let statusBar = StatusBarController()
    private lazy var control = ControlPortServer(target: statusBar)

    func applicationDidFinishLaunching(_ notification: Notification) {
        installSignalHandlers()
        statusBar.install()
        // 启动恢复先于控制通道：命令端口一开就能读到 phase=starting，不会把「恢复还没起跑」误读成「没恢复」
        statusBar.resumeKeepAliveIfNeeded()
        _ = control.start()   // 命令行控制通道（app 未运行时的 CLI 会先用 open 拉起本 app）
    }

    /// 退出前收尾：停引擎 + 撤闸（若在）。撤闸要弹授权窗，不能在同步返回里做完——
    /// 挂起退出（terminateLater），授权落定后再回话（用户取消也照退，残留走下次启动的菜单出口）。
    private var isTerminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        statusBar.prepareForTermination {
            // 回话排到下一拍：即使收尾同步完成（闸不在），reply 也必须发生在 return terminateLater 之后
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    /// SIGINT / SIGTERM（kill、launchd 关停）走完整退出路径：停引擎 + 撤闸（若在）+ 进程退出。
    /// 0.3.10 三点（quit 挂死修复配套，最小复现实证）：
    /// ① handler 跑在主队列排水内——terminate 排 run loop 不排主队列，否则 AppKit 对 .terminateLater
    ///    的嵌套等待会饿死排在主队列上的回话（同 quit 路径的自死锁，kill -TERM 假装被忽略）；
    /// ② 首个信号起 10s 兜底 exit(0)（全局队列，任何排水状态都可达）——电池档撤闸要弹授权窗，
    ///    无人在场时窗口没人答，兜底保证 kill -TERM 进程必死；免弹路径与有人应答时远快于 10s；
    /// ③ SIGINT+SIGTERM 同到只走一次：重复 terminate 只会重入 shouldTerminate 叠等待，无意义。
    private func installSignalHandlers() {
        var signaled = false
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                guard !signaled else { return }
                signaled = true
                // 先标记收尾再停引擎：phase 沿（关侧）不再触发撤闸，闸的收尾全部由
                // prepareForTermination 接管（含授权窗等待与退出回话）
                self.statusBar.beginTermination()
                EngineController.shared.stop()
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { exit(0) }
                RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

/// 菜单栏图标与菜单的主人：负责左右键分流、菜单快照生成、图标随保活状态切换。
final class StatusBarController: NSObject {
    private let engine = EngineController.shared
    private let login = LoginItemManager()
    private let sleepGuard = SleepGuardManager()
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []

    /// 退出收尾已启动（quit/信号路径共用，见 beginTermination）：phase 沿的关侧不再触发撤闸。
    private var isTerminating = false

    // MARK: - 自动停止（电量阈值 / 热压力 / 倒计时，见 StopRules.swift）
    private var safetyTimer: Timer?
    private var countdownDeadline: TimeInterval?   // 单调时钟（ProcessInfo.systemUptime 秒）
    private var lastAutoStop: AutoStopReason?
    private var lastAutoStopHuman: String?
    private var thermalObserver: NSObjectProtocol?
    /// 自动停止路径的 phase 沿不再触发撤闸：不在无人值守时弹管理员授权窗（闸残留由菜单出口/下次关闭收）
    private var skipNextReleaseOnInactive = false
    /// lastAutoStop 是预检拒开原因（非自动停止）——菜单据此显示「未开启」
    private var lastStopWasPreflight = false

    /// 标记退出收尾开始。信号 handler 在停引擎之前调用（先于 phase 沿到达）；
    /// prepareForTermination 开头也调用（菜单 quit 无信号路径）。
    func beginTermination() {
        isTerminating = true
    }

    // MARK: - 电源状态（IOPS）：保活中 + 电池供电 + 插电档 = 插电档挡不住合盖，给护栏
    private var powerSource: CFRunLoopSource?

    /// 当前是否在用电池（无电池设备/读不到按接电处理）
    static var onBattery: Bool {
        SystemSampler.batteryStatus().onBattery
    }

    /// 电源状态护栏：保活开着 + 电池 + 插电档 → 图标警示 + 菜单一键换档
    private var guardTripped: Bool {
        engine.isProtecting && Self.onBattery && keepAliveMode == .plugged
    }

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // 不常设 item.menu（常设 menu 会把右键也变成开菜单）——左右键都走 action 分流
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.toolTip = "左键：菜单　右键：快速开启/停止保活"
        statusItem = item

        // 保活状态变了就换图标（引擎在后台线程发通知，切回主线程再动 UI）
        engine.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refreshIcon() }
            .store(in: &cancellables)

        // 闸的生灭跟着保活的 phase 变化沿走（0.3.6 语义，2026-11-22 goal-088256 恢复；0.3.7 档位重构
        // 把这条链当「闸常驻」的实现细节删掉了）：活侧沿 → running 补闸；关侧沿 → 停/失败撤闸。
        // 关侧沿兜底两路：引擎意外死、启动失败（启动失败时没拉过闸，撤 = 清历史残留）。
        // 用户主动关走 stopKeepAlive 的原子序（先撤闸后停引擎），到这条沿时闸已撤=幂等空操作。
        // 只看变化沿，app 启动时的初始 .stopped 不触发（存量残留只走菜单出口，避免开机自动弹授权窗）。
        var lastPhase: EngineController.Phase = .stopped
        engine.$phase
            .receive(on: RunLoop.main)
            .sink { [weak self] phase in
                guard let self else { return }
                let wasRunning: Bool
                switch lastPhase {
                case .running: wasRunning = true
                default: wasRunning = false
                }
                let wasActive: Bool
                switch lastPhase {
                case .starting, .running: wasActive = true
                default: wasActive = false
                }
                let nowRunning: Bool
                switch phase {
                case .running: nowRunning = true
                default: nowRunning = false
                }
                let nowInactive: Bool
                switch phase {
                case .stopped, .failed: nowInactive = true
                default: nowInactive = false
                }
                lastPhase = phase
                if nowRunning, !wasRunning {
                    // 进入 running 才补闸：建屏失败不弹（开保活＝此时才真正兑现「合盖不睡」）
                    // 先核对当前仍在保护：若这条历史 .running 沿迟于自动停止到达（相位已是 stopped），不再补闸/开监控
                    if self.engine.isProtecting {
                        self.pullGuardIfNeeded()
                        self.startSafetyMonitoring()
                    }
                } else if wasActive, nowInactive {
                    // 退出收尾期间不沿触发撤闸：闸的收尾由 prepareForTermination 接管
                    // （含授权窗等待与退出回话）；沿再排一份撤闸会把「用户取消也照退」
                    // 变成再弹一次授权窗的重试
                    self.stopSafetyMonitoring()
                    if self.skipNextReleaseOnInactive {
                        self.skipNextReleaseOnInactive = false
                    } else if !isTerminating {
                        self.releaseGuardIfNeeded()
                    }
                }
            }
            .store(in: &cancellables)
        refreshIcon()

        // 电源变化（插/拔电）即时刷新图标（护栏态的进与退）
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let controller = Unmanaged<StatusBarController>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                controller.refreshIcon()
                controller.evaluateSafety()
            }
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource(callback, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSource = src
        }

        // 热压力变化即时评估（另有 5s 轮询兜底）
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.evaluateSafety() }
    }

    private func refreshIcon() {
        guard let button = statusItem?.button else { return }
        // 四态：护栏警示最高优先（保活中+电池+插电档=合盖会睡），
        // 保活中=实心闪电，启动中=空心闪电（建屏那 0.25s 有系统卡顿，先给即时反馈），未保活=zzz
        let symbol: String
        if guardTripped {
            symbol = "exclamationmark.triangle"
        } else if engine.isProtecting {
            symbol = "bolt.circle.fill"
        } else if case .starting = engine.phase {
            symbol = "bolt.circle"
        } else {
            symbol = "zzz"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "ClamAwake")
        image?.isTemplate = true
        button.image = image
    }

    // MARK: - 鼠标分流

    @objc private func statusItemClicked(_ sender: Any?) {
        let type = NSApp.currentEvent?.type
        if type == .rightMouseUp || type == .rightMouseDown {
            toggleKeepAlive()
        } else {
            showMenu()
        }
    }

    /// 在状态栏按钮正下方弹出菜单。
    /// 不用「临时挂 item.menu + performClick」的旧写法：performClick 会给按钮补一次合成点击，
    /// 造成一下点击闪两次；偶发还会因为 menu 挂载与当前事件时序错开而弹不出来。
    /// 也不用 popUpContextMenu（锚点是鼠标）：改用 popUp 指定按钮左边缘，菜单左缘与图标左缘对齐。
    private func showMenu() {
        guard let button = statusItem?.button else { return }
        let menu = buildMenu()
        // 显式指定外观：popUp 会继承状态栏按钮的 vibrancy（深色壁纸下菜单会跟着变暗），
        // 菜单应跟随系统外观（浅色模式=浅色菜单）。
        menu.appearance = NSApp.effectiveAppearance
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: button)
    }

    // MARK: - 保活开关（右键 + 菜单共用一条路径）

    // 档位持久化（UserDefaults key=keepAliveMode；缺省电池档——首要用户=移动携带；迁移 0.3.6 旧值 normal/power）
    private var keepAliveMode: KeepAliveMode {
        get {
            switch UserDefaults.standard.string(forKey: "keepAliveMode") {
            case "plugged", "normal": return .plugged
            default: return .battery   // battery/power/缺省都归电池档（0.3.7 收尾批：首要用户=移动携带）
            }
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "keepAliveMode") }
    }

    /// 启动中视作「已开」：右键此时按下 = 取消这次启动，而不是叠一次 start
    private var keepAliveOn: Bool {
        engine.isProtecting || engine.phase == .starting
    }

    @objc private func toggleKeepAlive() {
        setKeepAlive(!keepAliveOn)
    }

    private func setKeepAlive(_ on: Bool) {
        if on {
            startKeepAlive()
        } else {
            stopKeepAlive()
        }
        refreshIcon()
    }

    /// 开保活的唯一入口（菜单/右键/CLI/启动恢复共用）：只动引擎与持久化；
    /// 闸由 phase 变化沿补（进入 running 时，见 install()），建屏失败就不弹授权。
    private func startKeepAlive() {
        // 已开/启动中 = 空操作（引擎 start 幂等；不跑预检、不清 lastAutoStop、不发通知）
        guard !keepAliveOn else { return }
        lastAutoStop = nil
        lastAutoStopHuman = nil
        lastStopWasPreflight = false
        // 开启前预检：电量/热压力已越线时不启动——不建屏、不弹上闸授权；写明原因供 status/菜单读
        if let reason = preflightStopReason() {
            let rules = stopRules
            let sample = sampleNow(deadline: nil)
            lastAutoStop = reason
            lastAutoStopHuman = Self.autoStopHumanText(reason: reason, sample: sample, rules: rules)
            lastStopWasPreflight = true
            // 被拒的开启尝试不保留两拍预告标记——条件恢复后的下一拍必须重新预告，不能直接弹授权窗
            ControlAuth.consume()
            ShellEventLog.append("start-blocked reason=\(reason.rawValue) \(Self.autoStopDetail(reason: reason, sample: sample, rules: rules))")
            Self.postNotification(title: "ClamAwake 未开启", body: lastAutoStopHuman ?? "")
            return
        }
        engine.start()
        UserDefaults.standard.set(true, forKey: "resumeKeepAliveOnLaunch")
    }

    /// 关保活（原子）：电池档且闸在 = 先撤闸、后停引擎——撤闸被取消 → 整个关闭回滚
    /// （保活照跑、图标仍是开启态、resume 键不动）；闸不在（插电档或闸已撤）= 直接停，无弹窗路径。
    /// 撤闸弹窗期间引擎还在跑，图标保持开启态；授权落定（whenDone）才决定是否真的关。
    /// 其余两路（引擎意外死/启动失败）不在这里：引擎已死无法回滚，由 phase 变化沿兜底。
    private func stopKeepAlive() {
        sleepGuard.refresh()
        // isApplying 也算「闸在途」：写入飞行中（如刚开就关）排进 pendingTarget 接续链——
        // 否则刷新读数还是旧值（未落闸）时直接停引擎，写入完成后闸落下，就是半关闭态。
        guard keepAliveMode == .battery, sleepGuard.isEnabled || sleepGuard.isApplying else {
            finishStop()
            return
        }
        sleepGuard.setEnabled(false, whenDone: { [weak self] in
            guard let self else { return }
            self.sleepGuard.refresh()
            // 用户取消 / 撤销失败：闸还在 → 关闭整体未发生，什么都不做
            guard !self.sleepGuard.isEnabled else { return }
            self.finishStop()
        })
    }

    /// 落回关闭态的唯一动作：停引擎 + 清恢复键 + 图标落回关闭态。
    /// 两个调用者：stopKeepAlive 撤闸成立后的关闭、pullGuardIfNeeded 补闸被拒后的开启回滚。
    /// 到达这里时闸一定不在（撤闸已成立 / 本次没拉上）——停引擎后 phase 沿上的撤闸是幂等空操作。
    private func finishStop() {
        engine.stop()
        UserDefaults.standard.set(false, forKey: "resumeKeepAliveOnLaunch")
        refreshIcon()
    }

    /// 电池档完整性：保活承诺「合盖必不睡」，闸缺失时兑现不了——补拉（弹一次授权；闸已在=免弹）
    /// 开启原子化（对称 stopKeepAlive 的关闭原子化）：补闸被拒 / pmset 写入失败 → 整个开启回滚，
    /// 不留「图标亮着、合盖却会睡」的半开启态。允许（闸已落）→ 保活继续，无事发生。
    private func pullGuardIfNeeded() {
        guard keepAliveMode == .battery else { return }
        sleepGuard.refresh()
        guard !sleepGuard.isEnabled else { return }
        sleepGuard.setEnabled(true, whenDone: { [weak self] in
            guard let self else { return }
            self.sleepGuard.refresh()
            // 闸已落 = 开启成立，什么都不做；闸没落（用户不允许 / 写入失败）= 回滚整个开启
            guard !self.sleepGuard.isEnabled else { return }
            // 授权飞行期间用户切到了插电档：该档不依赖闸，回滚会误杀刚切过去的保活——不滚
            guard self.keepAliveMode == .battery else { return }
            self.finishStop()
        })
    }

    private func releaseGuardIfNeeded() {
        sleepGuard.refresh()
        if sleepGuard.isEnabled {
            sleepGuard.setEnabled(false)
        }
    }

    // MARK: - 自动停止（电量阈值 / 热压力 / 倒计时）

    private var stopRules: StopRules {
        get { StopRules.load(from: .standard) }
        set { newValue.save(to: .standard) }
    }

    /// 配置变化统一入口：持久化 → 运行中改倒计时按新时长重计 → 立即重评（可能马上触发）
    private func applyStopRules(_ newRules: StopRules) {
        let old = stopRules
        stopRules = newRules
        if newRules.countdownMinutes != old.countdownMinutes, engine.isProtecting {
            countdownDeadline = newRules.countdownMinutes > 0
                ? ProcessInfo.processInfo.systemUptime + Double(newRules.countdownMinutes) * 60 : nil
        }
        if engine.isProtecting { evaluateSafety() }
    }

    /// 保活进入 running 时开始监控：按规则设倒计时起点，起 5s 轮询，并立刻评估一次
    private func startSafetyMonitoring() {
        stopSafetyMonitoring()
        let minutes = stopRules.countdownMinutes
        countdownDeadline = minutes > 0
            ? ProcessInfo.processInfo.systemUptime + Double(minutes) * 60 : nil
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.evaluateSafety()
        }
        RunLoop.main.add(timer, forMode: .common)
        safetyTimer = timer
        // 建屏成立这一拍就评：热压力/电量在开启前已越线时立刻停（倒计时此刻刚起算，不会命中）
        DispatchQueue.main.async { [weak self] in self?.evaluateSafety() }
    }

    private func stopSafetyMonitoring() {
        safetyTimer?.invalidate()
        safetyTimer = nil
        countdownDeadline = nil
    }

    private func sampleNow(deadline: TimeInterval?) -> StopSample {
        let battery = SystemSampler.batteryStatus()
        return StopSample(
            onBattery: battery.onBattery,
            batteryPercent: battery.percent,
            thermal: SystemSampler.thermalLevel(),
            now: ProcessInfo.processInfo.systemUptime,
            countdownDeadline: deadline
        )
    }

    /// 开启前预检只看电量与热压力（倒计时从进入 running 才起算）
    private func preflightStopReason() -> AutoStopReason? {
        StopPolicy.evaluate(rules: stopRules, sample: sampleNow(deadline: nil))
    }

    /// 运行中评估；命中则自动停止并写读数（日志 + 菜单 + status）
    private func evaluateSafety() {
        guard engine.isProtecting else { return }
        let rules = stopRules
        let sample = sampleNow(deadline: countdownDeadline)
        guard let reason = StopPolicy.evaluate(rules: rules, sample: sample) else { return }
        performAutoStop(reason: reason, sample: sample, rules: rules)
    }

    private func performAutoStop(reason: AutoStopReason, sample: StopSample, rules: StopRules) {
        guard engine.isProtecting else { return }
        lastAutoStop = reason
        lastAutoStopHuman = Self.autoStopHumanText(reason: reason, sample: sample, rules: rules)
        lastStopWasPreflight = false
        stopSafetyMonitoring()
        ShellEventLog.append("auto-stop reason=\(reason.rawValue) \(Self.autoStopDetail(reason: reason, sample: sample, rules: rules))")
        // 先停引擎、清恢复键：虚拟屏消失、caffeinate 退出。
        // 电池档的禁睡闸不在这里弹授权窗（无人值守时窗无人应答）：phase 沿的撤闸被跳过，
        // 闸保留为残留，菜单既有「恢复系统睡眠默认」出口/下次手动停止再收——文档如实写明此边界。
        skipNextReleaseOnInactive = true
        finishStop()
        Self.postNotification(title: "ClamAwake 已自动停止", body: lastAutoStopHuman ?? "")
    }

    static func autoStopDetail(reason: AutoStopReason, sample: StopSample, rules: StopRules) -> String {
        switch reason {
        case .battery:
            return "battery_percent=\(sample.batteryPercent.map(String.init) ?? "unknown") threshold=\(rules.batteryStopPercent)"
        case .thermal:
            return "thermal=\(sample.thermal.name)"
        case .countdown:
            return "countdown_minutes=\(rules.countdownMinutes)"
        }
    }

    static func autoStopHumanText(reason: AutoStopReason, sample: StopSample, rules: StopRules) -> String {
        switch reason {
        case .battery:
            return "电量 \(sample.batteryPercent.map(String.init) ?? "?")% 已到停止阈值 \(rules.batteryStopPercent)%"
        case .thermal:
            return "设备温度偏高（热压力 \(sample.thermal.name)）"
        case .countdown:
            return "倒计时 \(rules.countdownMinutes) 分钟已到"
        }
    }

    /// best-effort 用户通知：失败不影响停止本身（不重试、不阻塞主线程）
    static func postNotification(title: String, body: String) {
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
        }
        let script = "display notification \"\(escape(body))\" with title \"\(escape(title))\""
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
    }

    /// 启动恢复（resumeKeepAliveOnLaunch）：走与手动开保活同一条路径（同一状态机、同一持久化、同一补闸链）。
    /// 建屏是瞬态动作，失败重试 2 次——只重试引擎启动，不重试授权窗（用户取消就不反复弹）。
    func resumeKeepAliveIfNeeded() {
        guard UserDefaults.standard.bool(forKey: "resumeKeepAliveOnLaunch") else { return }
        startKeepAlive()
        refreshIcon()
        scheduleResumeRetry(remaining: 2)
    }

    private func scheduleResumeRetry(remaining: Int) {
        guard remaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            guard case .failed = self.engine.phase else { return }
            self.startKeepAlive()
            self.scheduleResumeRetry(remaining: remaining - 1)
        }
    }

    /// 退出前收尾：停引擎 + 撤闸（若在），授权结果落定后回调（quit 路径用它挂起退出）。
    func prepareForTermination(_ completion: @escaping () -> Void) {
        beginTermination()
        engine.stop()
        if sleepGuard.isApplying {
            // 有写入在飞（刚开保活弹的授权窗）：等它落定再按结果撤——授权成立就撤，用户取消则本就无闸
            sleepGuard.setEnabled(false, whenDone: completion)
            return
        }
        sleepGuard.refresh()
        guard sleepGuard.isEnabled else {
            completion()
            return
        }
        sleepGuard.setEnabled(false, whenDone: completion)
    }

    // MARK: - 命令行控制（CFMessagePort 回调，主线程）

    /// 两拍授权预告（goal-1e0095，CLI 专用）：这条命令会不会弹管理员授权窗？
    /// 会 → 第一拍只回预告、不执行（写标记）；5 分钟内重跑同一条命令（第二拍）才放行原逻辑去弹窗。
    /// 免弹路径（闸已是目标值）不在两拍内：直接照常执行。
    private func authPreviewReply(for request: String) -> String? {
        guard let prompt = guardPrompt(for: request) else { return nil }
        if ControlAuth.announced(for: request) {
            ControlAuth.consume()
            return nil
        }
        ControlAuth.announce(for: request)
        return ControlAuth.preview(prompt: prompt)
    }

    /// 「这条命令将弹授权窗」的判定——与实际弹窗条件对齐：只有电池档需要系统级禁睡；
    /// 闸已是目标值 = 免弹（setEnabled 的 no-op 分支），不进两拍。
    private func guardPrompt(for request: String) -> String? {
        let wantsStart: Bool
        switch request {
        case "start": wantsStart = true
        case "stop": wantsStart = false
        case "toggle": wantsStart = !keepAliveOn
        default: return nil
        }
        guard keepAliveMode == .battery else { return nil }
        sleepGuard.refresh()
        if wantsStart {
            // 已开/启动中 = 空操作（引擎 start 幂等，无 phase 沿就不补闸）
            guard !keepAliveOn, !sleepGuard.isEnabled else { return nil }
            // 预检会拒开（电量/热压力已越线）：不会弹窗，别进两拍
            guard preflightStopReason() == nil else { return nil }
            return "即将弹出管理员授权窗：请先告知用户「输密码以允许合盖不睡眠」，用户准备好后重新执行本命令"
        }
        // 关：闸在（或写入在途）才要授权撤闸；闸不在 = 直接停，无弹窗
        guard sleepGuard.isEnabled || sleepGuard.isApplying else { return nil }
        return "即将弹出管理员授权窗：请先告知用户「输密码以恢复系统默认睡眠」，用户准备好后重新执行本命令"
    }

    /// 命令行命令 → 与菜单/右键完全相同的功能路径（返回状态文本）
    func handle(controlCommand request: String) -> String {
        if let preview = authPreviewReply(for: request) { return preview }
        switch request {
        case "status":
            return statusReport()
        case "start":
            setKeepAlive(true)
            return statusReport()
        case "stop":
            setKeepAlive(false)
            return statusReport()
        case "toggle":
            setKeepAlive(!keepAliveOn)
            return statusReport()
        case "login on":
            login.enable()
            return statusReport()
        case "login off":
            login.disable()
            return statusReport()
        case "mode plugged":
            setKeepAliveMode(.plugged)
            return statusReport()
        case "mode battery":
            setKeepAliveMode(.battery)
            return statusReport()
        case "battery-stop on", "battery-stop off":
            var rules = stopRules
            rules.batteryStopEnabled = request.hasSuffix("on")
            applyStopRules(rules)
            return statusReport()
        case "thermal-stop on", "thermal-stop off":
            var rules = stopRules
            rules.thermalStopEnabled = request.hasSuffix("on")
            applyStopRules(rules)
            return statusReport()
        case "countdown off":
            var rules = stopRules
            rules.countdownMinutes = 0
            applyStopRules(rules)
            return statusReport()
        case let req where req.hasPrefix("battery-stop "):
            guard let pct = Int(req.dropFirst("battery-stop ".count)), StopRules.validBatteryPercent(pct) else {
                return "error=电量阈值需在 \(StopRules.batteryStopPercentRange.lowerBound)-\(StopRules.batteryStopPercentRange.upperBound) 之间"
            }
            var rules = stopRules
            rules.batteryStopPercent = pct
            rules.batteryStopEnabled = true
            applyStopRules(rules)
            return statusReport()
        case let req where req.hasPrefix("countdown "):
            guard let minutes = Int(req.dropFirst("countdown ".count)), StopRules.validCountdownMinutes(minutes) else {
                return "error=倒计时分钟需在 \(StopRules.countdownMinutesRange.lowerBound)-\(StopRules.countdownMinutesRange.upperBound) 之间（关闭用 countdown off）"
            }
            var rules = stopRules
            rules.countdownMinutes = minutes
            applyStopRules(rules)
            return statusReport()
        case "quit":
            // terminate 必须排在 run loop 上，不能排主队列：AppKit 对 .terminateLater 会在「主队列
            // 排水」内部再套一层事件循环等回话，而排水不可重入——排在主队列的 reply 永远排不上水，
            // quit 自死锁（0.3.8/0.3.9 的 quit 不退 + SIGTERM 被忽略同根；最小复现实证）。
            // run loop block 由嵌套循环正常服务，回话（主队列 block）在等待期内照常排水。
            RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
            return "bye"
        default:
            return "error=未知命令 \(request)"
        }
    }

    /// 机器可读状态（CLI status / start --wait 消费）
    private func statusReport() -> String {
        sleepGuard.refresh()   // pmset 读数实时
        login.syncStatus()
        var lines: [String] = []
        switch engine.phase {
        case .stopped:
            lines.append("phase=stopped")
            lines.append("display_id=")
        case .starting:
            lines.append("phase=starting")
            lines.append("display_id=")
        case .running(let id):
            lines.append("phase=running")
            lines.append("display_id=\(id)")
        case .failed(let message):
            lines.append("phase=failed")
            lines.append("display_id=")
            lines.append("error=\(message.replacingOccurrences(of: "\n", with: " "))")
        }
        lines.append("protecting=\(engine.isProtecting ? "yes" : "no")")
        lines.append("login=\(login.isEnabled ? "on" : "off")")
        lines.append("sleep_guard=\(sleepGuard.isEnabled ? "on" : "off")")
        lines.append("mode=\(keepAliveMode.rawValue)")
        lines.append("power=\(Self.onBattery ? "battery" : "ac")")
        let rules = stopRules
        lines.append("battery_stop=\(rules.batteryStopEnabled ? "\(rules.batteryStopPercent)" : "off")")
        lines.append("thermal_stop=\(rules.thermalStopEnabled ? "on" : "off")")
        lines.append("countdown=\(rules.countdownMinutes > 0 ? "\(rules.countdownMinutes)" : "off")")
        if engine.isProtecting, let deadline = countdownDeadline {
            let remain = max(0, Int(deadline - ProcessInfo.processInfo.systemUptime))
            lines.append("countdown_remaining=\(remain)")
        } else {
            lines.append("countdown_remaining=")
        }
        lines.append("last_auto_stop=\(lastAutoStop?.rawValue ?? "")")
        return lines.joined(separator: "\n")
    }

    // MARK: - 菜单（每次打开现算快照）

    /// 测试接缝：构造真实菜单对象供单测核对结构/勾选态与 action 路径（不弹菜单）
    func buildMenuForTesting() -> NSMenu { buildMenu() }

    private func buildMenu() -> NSMenu {
        sleepGuard.refresh()          // pmset 读数实时刷新（不碰 lastError）
        login.syncStatus()            // 系统设置里改过登录项也能反映出来
        let currentRules = stopRules

        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(plain(phaseText))
        if case .failed(let message) = engine.phase {
            menu.addItem(caption(message))
        }
        if let message = login.lastError { menu.addItem(caption(message)) }
        if let message = sleepGuard.lastError { menu.addItem(caption(message)) }
        if let reason = lastAutoStop {
            let human = lastAutoStopHuman ?? reason.rawValue
            menu.addItem(caption(lastStopWasPreflight ? "上次未开启：\(human)" : "上次自动停止：\(human)"))
        }
        if engine.isProtecting, let deadline = countdownDeadline {
            let remain = max(0, Int(deadline - ProcessInfo.processInfo.systemUptime))
            menu.addItem(caption("倒计时剩余：\(remain / 60) 分 \(remain % 60) 秒"))
        }
        if sleepGuard.isEnabled {
            menu.addItem(caption("系统级禁睡：开"))
            // 两种异常残留给恢复出口：插电档本不该有闸；保活没在跑时闸该随保活已经撤掉
            if keepAliveMode == .plugged || !keepAliveOn {
                menu.addItem(caption("⚠ 系统级禁睡仍开着（合盖不睡但屏幕会亮着）"))
                let restore = NSMenuItem(title: "恢复系统睡眠默认", action: #selector(disableSleepGuard), keyEquivalent: "")
                restore.target = self
                restore.isEnabled = !sleepGuard.isApplying
                menu.addItem(restore)
                if sleepGuard.isApplying { menu.addItem(caption("等待管理员确认…")) }
            }
        }
        if guardTripped {
            menu.addItem(caption("⚠ 正用电池——当前档只在充电时不睡，合盖会睡"))
            let fix = NSMenuItem(title: "切换到：任何情况都不睡", action: #selector(switchToBatteryMode), keyEquivalent: "")
            fix.target = self
            menu.addItem(fix)
        }
        menu.addItem(.separator())

        let keep = NSMenuItem(title: keepAliveOn ? "关闭合盖不睡眠" : "开启合盖不睡眠",
                              action: #selector(toggleKeepAlive), keyEquivalent: "")
        keep.target = self
        menu.addItem(keep)
        let batteryItem = NSMenuItem(title: "任何情况都不睡（开关时需授权）",
                                     action: #selector(chooseBatteryMode), keyEquivalent: "")
        batteryItem.target = self
        batteryItem.indentationLevel = 1
        batteryItem.state = keepAliveMode == .battery ? .on : .off
        menu.addItem(batteryItem)
        let pluggedItem = NSMenuItem(title: "只在充电时不睡",
                                     action: #selector(choosePluggedMode), keyEquivalent: "")
        pluggedItem.target = self
        pluggedItem.indentationLevel = 1
        pluggedItem.state = keepAliveMode == .plugged ? .on : .off
        menu.addItem(pluggedItem)
        menu.addItem(.separator())

        menu.addItem(buildAutoStopRoot(rules: currentRules))
        menu.addItem(.separator())

        let startAtLogin = NSMenuItem(title: "开机自启", action: #selector(toggleLaunchItem), keyEquivalent: "")
        startAtLogin.target = self
        startAtLogin.state = login.isEnabled ? .on : .off
        menu.addItem(startAtLogin)

        if login.needsApproval {
            let approval = NSMenuItem(title: "登录项待批准：在系统设置中查看…",
                                      action: #selector(openLoginItemsSettings), keyEquivalent: "")
            approval.target = self
            menu.addItem(approval)
        }

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 ClamAwake", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        menu.addItem(caption("ClamAwake v0.3.11"))
        return menu
    }

    private var phaseText: String {
        switch engine.phase {
        case .stopped:
            return "当前状态：未开启"
        case .starting:
            return "当前状态：启动中…"
        case .running(let id):
            return "当前状态：合盖不睡眠中（虚拟屏 id=\(id)）"
        case .failed:
            return "当前状态：启动失败"
        }
    }

    /// 灰色说明行（原 SwiftUI 里的小字 caption）
    private func plain(_ text: String) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func caption(_ text: String) -> NSMenuItem {
        let item = plain(text)
        item.attributedTitle = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
        )
        return item
    }

    // MARK: - 菜单动作

    @objc private func toggleLaunchItem() {
        if login.isEnabled {
            login.disable()
        } else {
            login.enable()
        }
    }

    /// 切换档位（菜单/CLI 同路径）。闸跟着保活走（0.3.6 语义恢复）：
    /// 切电池档且保活开着 → 补闸（弹一次授权；闸已在则免弹）；切插电档 → 撤闸（弹一次授权；闸已撤则免弹）。
    /// 切电池档而保活关着 → 不弹：闸的存在服务保活承诺，开保活时由 phase 变化沿补。
    private func setKeepAliveMode(_ mode: KeepAliveMode) {
        keepAliveMode = mode
        sleepGuard.refresh()
        if mode == .battery {
            if engine.isProtecting && !sleepGuard.isEnabled {
                sleepGuard.setEnabled(true)
            }
        } else if sleepGuard.isEnabled {
            sleepGuard.setEnabled(false)
        }
    }

    @objc private func choosePluggedMode() { setKeepAliveMode(.plugged) }

    @objc private func chooseBatteryMode() { setKeepAliveMode(.battery) }

    // MARK: - 自动停止子菜单（每次打开现算快照）

    private func buildAutoStopRoot(rules: StopRules) -> NSMenuItem {
        let root = NSMenuItem(title: "自动停止", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false

        let batteryToggle = NSMenuItem(title: "电量低时停止（仅用电池时）",
                                       action: #selector(toggleBatteryStop), keyEquivalent: "")
        batteryToggle.target = self
        batteryToggle.state = rules.batteryStopEnabled ? .on : .off
        sub.addItem(batteryToggle)

        let percentItem = NSMenuItem(title: "停止电量", action: nil, keyEquivalent: "")
        let percentMenu = NSMenu()
        percentMenu.autoenablesItems = false
        var percentPresets = StopRules.batteryPresets
        if !percentPresets.contains(rules.batteryStopPercent) { percentPresets.append(rules.batteryStopPercent) }
        for pct in percentPresets.sorted() {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(chooseBatteryStopPercent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pct
            item.state = rules.batteryStopPercent == pct ? .on : .off
            percentMenu.addItem(item)
        }
        percentItem.submenu = percentMenu
        sub.addItem(percentItem)

        let thermalItem = NSMenuItem(title: "过热时停止",
                                     action: #selector(toggleThermalStop), keyEquivalent: "")
        thermalItem.target = self
        thermalItem.state = rules.thermalStopEnabled ? .on : .off
        sub.addItem(thermalItem)

        let countdownItem = NSMenuItem(title: "倒计时", action: nil, keyEquivalent: "")
        let countdownMenu = NSMenu()
        countdownMenu.autoenablesItems = false
        var countdownPresets = StopRules.countdownPresets
        if rules.countdownMinutes > 0 && !countdownPresets.contains(rules.countdownMinutes) {
            countdownPresets.append(rules.countdownMinutes)
        }
        for minutes in countdownPresets {
            let item = NSMenuItem(title: minutes == 0 ? "关闭" : "\(minutes) 分钟",
                                  action: #selector(chooseCountdown(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = minutes
            item.state = rules.countdownMinutes == minutes ? .on : .off
            countdownMenu.addItem(item)
        }
        countdownItem.submenu = countdownMenu
        sub.addItem(countdownItem)

        root.submenu = sub
        return root
    }

    @objc private func toggleBatteryStop() {
        var rules = stopRules
        rules.batteryStopEnabled.toggle()
        applyStopRules(rules)
    }

    @objc private func chooseBatteryStopPercent(_ sender: NSMenuItem) {
        guard let pct = sender.representedObject as? Int else { return }
        var rules = stopRules
        rules.batteryStopPercent = StopRules.clampedBatteryPercent(pct)
        rules.batteryStopEnabled = true
        applyStopRules(rules)
    }

    @objc private func toggleThermalStop() {
        var rules = stopRules
        rules.thermalStopEnabled.toggle()
        applyStopRules(rules)
    }

    @objc private func chooseCountdown(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int,
              minutes == 0 || StopRules.validCountdownMinutes(minutes) else { return }
        var rules = stopRules
        rules.countdownMinutes = minutes
        applyStopRules(rules)
    }

    @objc private func switchToBatteryMode() {
        setKeepAliveMode(.battery)
    }

    @objc private func openLoginItemsSettings() {
        NSWorkspace.shared.open(LoginItemManager.loginItemsSettingsURL)
    }

    /// 残留出口：单独关闭系统级防睡（插电档而闸仍开、或保活已停而闸仍开时出现在菜单里——撤闸被取消/异常遗留）
    @objc private func disableSleepGuard() {
        sleepGuard.setEnabled(false)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
