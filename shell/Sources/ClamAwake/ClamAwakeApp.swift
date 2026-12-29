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
// 状态持久化：保活开着时退出 app（例如合盖前误退），下次启动按恢复门判定是否恢复保活——
// 服务模式以 daemon state.desired 为唯一授权（本地 resumeKeepAliveOnLaunch 只是提示）；回退模式沿用本地键。
// 托盘图标四态：护栏警示 = exclamationmark.triangle（保活中+电池+插电档），保活中 = bolt.circle.fill（实心），
// 启动中 = bolt.circle（空心），未保活 = zzz（一眼可辨状态）。

import AppKit
import Combine
import IOKit.ps

/// 保活档位：插电档=保活只靠虚拟屏+断言（零密码）；电池档=保活时加 pmset 禁睡（进入 running 补闸、
/// 保活停/失败撤闸，各弹一次授权；闸已在=免弹）。电池合盖走硬件事件路径，断言与虚拟屏均挡不住
/// （2026-11-21 实测），唯 pmset 全覆盖。
enum KeepAliveMode: String, Equatable {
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

/// GateController 的宿主代理（StatusBarController 持有，避免 init 期自引用）。
final class StatusBarGateHost: GateControllerHost {
    weak var owner: StatusBarController?

    var keepAliveMode: KeepAliveMode { owner?.gateKeepAliveMode ?? .battery }
    var keepAliveOn: Bool { owner?.gateKeepAliveOn ?? false }
    var isProtecting: Bool { owner?.gateIsProtecting ?? false }
    var preflightOK: Bool { owner?.gatePreflightOK ?? true }
    func applyGateMode(_ mode: KeepAliveMode) { owner?.gateApplyMode(mode) }
    func finishStopForGate() { owner?.gateFinishStop() }
    func terminateForGate() { owner?.gateTerminate() }
    func postGateNotification(title: String, body: String) {
        StatusBarController.postNotification(title: title, body: body)
    }
}

/// 菜单栏图标与菜单的主人：负责左右键分流、菜单快照生成、图标随保活状态切换。
/// 闸的写入/确认/回退/恢复门全部委托 GateController（gate）；本类只管保活状态机与菜单。
final class StatusBarController: NSObject {
    private let engine: EngineController
    private let login = LoginItemManager()
    private let sleepGuard: SleepGuardManager
    private let gateHost: StatusBarGateHost
    let gate: GateController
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
    /// 本次开启的来源（进入 running 补闸时用于确认窗/日志：menu/cli/resume）
    private var pendingStartSource: GateSource = .menu
    /// 本次开启的原始 CLI 请求串（toggle 时保留 toggle 供确认窗/日志 source 使用；评审 M-1）
    private var pendingStartRequestText: String?

    /// 标记退出收尾开始。信号 handler 在停引擎之前调用（先于 phase 沿到达）；
    /// prepareForTermination 开头也调用（菜单 quit 无信号路径）。
    func beginTermination() {
        isTerminating = true
    }

    override init() {
        let engine = EngineController.shared
        let sleepGuard = SleepGuardManager()
        let host = StatusBarGateHost()
        self.engine = engine
        self.sleepGuard = sleepGuard
        self.gateHost = host
        self.gate = GateController(host: host, fallback: sleepGuard)
        super.init()
        host.owner = self
    }

    /// 测试接缝：注入现成 GateController（菜单/状态单测不触发真实服务探测或确认窗）。
    init(gate: GateController, sleepGuard: SleepGuardManager? = nil) {
        let host = StatusBarGateHost()
        self.engine = EngineController.shared
        self.sleepGuard = sleepGuard ?? SleepGuardManager()
        self.gateHost = host
        self.gate = gate
        super.init()
        host.owner = self
    }

    // MARK: - 给 GateControllerHost 的转发入口

    var gateKeepAliveMode: KeepAliveMode { keepAliveMode }
    var gateKeepAliveOn: Bool { keepAliveOn }
    var gateIsProtecting: Bool { engine.isProtecting }
    var gatePreflightOK: Bool { preflightStopReason() == nil }

    func gateApplyMode(_ mode: KeepAliveMode) {
        keepAliveMode = mode
        refreshIcon()
    }

    /// 闸侧流程落回关闭态：停引擎 + 清恢复键 + 图标；phase 沿不再重复撤闸。
    func gateFinishStop() {
        let wasActive = keepAliveOn
        if wasActive { skipNextReleaseOnInactive = true }
        finishStop()
    }

    func gateTerminate() {
        RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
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
        // 用户主动关走 GateController.requestStop（先撤闸后停引擎），到这条沿时闸已撤且 skip 标记跳过。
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
                        self.gate.handleEnteredRunning(source: self.pendingStartSource,
                                                      requestText: self.pendingStartRequestText)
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
                        self.gate.handleEngineInactive()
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
        gate.refreshProbe()   // 菜单状态/文案按最近一次探测（服务就绪与否）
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
        if keepAliveOn {
            gate.requestStop(source: .menu)
        } else {
            startKeepAlive(source: .menu)
        }
        refreshIcon()
    }

    /// 开保活的唯一入口（菜单/右键/CLI/启动恢复共用）：只动引擎与持久化；
    /// 闸由 phase 变化沿补（进入 running 时由 GateController.handleEnteredRunning 判定与确认）。
    private func startKeepAlive(source: GateSource, requestText: String? = nil) {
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
        pendingStartSource = source
        pendingStartRequestText = requestText
        skipNextReleaseOnInactive = false
        gate.noteStartRequested()
        engine.start()
        UserDefaults.standard.set(true, forKey: "resumeKeepAliveOnLaunch")
    }

    /// 落回关闭态的唯一动作：停引擎 + 清恢复键 + 图标落回关闭态（闸侧已由 GateController 处理）。
    private func finishStop() {
        engine.stop()
        UserDefaults.standard.set(false, forKey: "resumeKeepAliveOnLaunch")
        refreshIcon()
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
        // 自动停止不弹确认窗：服务模式由 GateController 直接 release（即使未持租约也确保闸 off/清 desired）；
        // 回退模式保留 0.3.11 边界（不调用 release，闸残留由菜单出口/下次关闭收）。
        gate.cancelForStateChange()
        skipNextReleaseOnInactive = true
        finishStop()
        gate.performAutoStopRelease(reason: reason.rawValue)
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

    /// 启动恢复门（§4.2）：服务模式唯一授权=daemon state.desired（现读）；本地键只是提示。
    /// 回退模式沿用 0.3.11 本地键；desired=false 且 battery → 清键不启动；desired 未知 → fail-closed。
    /// 建屏是瞬态动作，失败重试 2 次——只重试引擎启动，不重试授权窗（用户取消就不反复弹）。
    func resumeKeepAliveIfNeeded() {
        attemptResumeStart(remainingRetries: 2, remainingServiceDefers: 12)
    }

    /// 启动恢复的每次尝试（首次与重试共用；评审 C-2）：必须重新 evaluateResume（现读 daemon desired 与
    /// 当前 mode），不得沿用旧决策直接 start；票据绑定本次评估，handleEnteredRunning(.resume) 消费一次。
    /// `remainingServiceDefers`：掌闸服务 unavailable（冷启动）时的 defer 预算（0.4.1，goal-0c75e0）
    /// ——服务按需拉起需要时间，短间隔重试等它就绪；预算耗尽 fail-closed（只记录，不弹密码窗）。
    func attemptResumeStart(remainingRetries: Int, remainingServiceDefers: Int) {
        let local = UserDefaults.standard.bool(forKey: "resumeKeepAliveOnLaunch")
        guard local else { return }
        let preflightOK = preflightStopReason() == nil
        let evaluated = gate.evaluateResume(localResumeKey: local, preflightOK: preflightOK)
        switch evaluated.decision {
        case .noOp:
            return
        case .fallback:
            startKeepAlive(source: .resume)
            refreshIcon()
            scheduleResumeRetry(remainingRetries: remainingRetries)
        case .allowBattery, .allowPlugged:
            gate.logEvent("resume-allowed")
            startKeepAlive(source: .resume)
            refreshIcon()
            scheduleResumeRetry(remainingRetries: remainingRetries)
        case .deferServiceUnavailable:
            if remainingServiceDefers > 0 {
                gate.logEvent("resume-deferred reason=service-unavailable left=\(remainingServiceDefers)")
                // 评审 I-1：服务就绪等待消耗独立的 defer 预算，不动 remainingRetries——
                // 否则入口 2 次重试预算在 3 次 defer 后耗尽，1.5s×12 的等待窗口名存实亡。
                scheduleResumeRetry(remainingRetries: remainingRetries,
                                    remainingServiceDefers: remainingServiceDefers - 1, interval: 1.5,
                                    consumesRetryBudget: false)
            } else {
                // 预算耗尽：fail-closed——保留本地键与 desired，不启动、不弹密码窗；下次启动再试
                gate.logEvent("resume-failed reason=service-unavailable")
                refreshIcon()
            }
        case .denyClear:
            UserDefaults.standard.set(false, forKey: "resumeKeepAliveOnLaunch")
            gate.logEvent("resume-denied reason=desired-false")
            refreshIcon()
        case .defer:
            if evaluated.desired == nil {
                gate.logEvent("resume-deferred reason=desired-unknown")
            } else {
                gate.logEvent("resume-deferred reason=preflight")
            }
            // 预检/desired 暂不可判：保留键，按剩余次数稍后再评估（每次仍重读 desired 与 mode）
            scheduleResumeRetry(remainingRetries: remainingRetries)
        }
    }

    /// consumesRetryBudget: false = 服务就绪等待（defer 预算自持，评审 I-1），触发时不消耗引擎重试预算。
    private func scheduleResumeRetry(remainingRetries: Int, remainingServiceDefers: Int = 0, interval: TimeInterval = 2.5, consumesRetryBudget: Bool = true) {
        guard remainingRetries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            // 0.4.1：改为「不在 running 才重试」——unavailable 冷启动 defer 期间引擎未启动（stopped），
            // 旧守卫（只认 .failed）会让 defer 永远排不上重试；运行中则无需再试。
            // 用户此间显式关闭会清本地 resume 键，attemptResumeStart 顶部 guard 自然终止循环。
            if case .running = self.engine.phase { return }
            // 评审 C-2：重试前重新 evaluateResume（重读 desired 与 mode），不直接 startKeepAlive(.resume)
            self.attemptResumeStart(remainingRetries: remainingRetries - (consumesRetryBudget ? 1 : 0),
                                    remainingServiceDefers: remainingServiceDefers)
        }
    }

    /// 退出前收尾：停引擎 + 撤闸（若在），授权结果落定后回调（quit 路径用它挂起退出）。
    /// 服务模式 release 失败/超时 invalidate 后仍回话退出；回退模式保持「取消也照退」（0.3.11）。
    func prepareForTermination(_ completion: @escaping () -> Void) {
        beginTermination()
        engine.stop()
        gate.prepareForTermination(completion)
    }

    // MARK: - 命令行控制（CFMessagePort 回调，主线程）

    /// 两拍首拍判定（CLI 专用）：会改闸且需要用户在场 → 第一拍只回预告、不执行（写标记）；
    /// 5 分钟内重跑同一条命令（第二拍）才消费标记并放行原逻辑。判定与文案统一在 GatePolicy。
    private func authPreviewReply(for request: String) -> String? {
        gate.authPreviewReply(for: request)
    }

    /// 命令行命令 → 与菜单/右键完全相同的功能路径（返回状态文本）
    func handle(controlCommand request: String) -> String {
        if let preview = authPreviewReply(for: request) { return preview }
        switch request {
        case "status":
            return statusReport()
        case "start":
            startKeepAlive(source: .cli)
            refreshIcon()
            waitForGateProgress()
            return statusReport()
        case "stop":
            gate.requestStop(source: .cli)
            refreshIcon()
            return statusReport()
        case "toggle":
            // 评审 M-1：toggle 的真实 CLI 路径保留 requestText="toggle" 到确认窗文案与 gate-confirm source
            if keepAliveOn {
                gate.requestStop(source: .cli, requestText: "toggle")
            } else {
                startKeepAlive(source: .cli, requestText: "toggle")
                waitForGateProgress()
            }
            refreshIcon()
            return statusReport()
        case "login on":
            login.enable()
            return statusReport()
        case "login off":
            login.disable()
            return statusReport()
        case "mode plugged":
            gate.requestMode(.plugged, source: .cli)
            refreshIcon()
            return statusReport()
        case "mode battery":
            gate.requestMode(.battery, source: .cli)
            refreshIcon()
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
            // 服务模式需撤闸：弹确认窗并立即返回状态快照（不退出）；允许后由 GateController 触发终止。
            // 回退模式/无闸可退：走终止链（terminate 必须排 run loop，不能排主队列——见 0.3.8/0.3.9 死锁实证）。
            if gate.requestQuit(source: .cli) {
                RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
                return "bye"
            }
            return statusReport()
        default:
            return "error=未知命令 \(request)"
        }
    }

    /// CLI 第二拍（start / toggle→开）在电池档：最多等 2s 让引擎进入 running 并把确认/授权窗状态挂上，
    /// 使返回的快照带 gate_pending=confirm/apply；**不等待用户点击**（第二拍立即快照、轮询判读语义不变）。
    private func waitForGateProgress(timeout: TimeInterval = 2.0) {
        guard keepAliveMode == .battery else { return }
        let deadline = Date().addingTimeInterval(timeout)
        var runningSince: Date?
        while Date() < deadline {
            if gate.pendingLabel != "" { break }
            switch engine.phase {
            case .starting:
                runningSince = nil
            case .running:
                if runningSince == nil { runningSince = Date() }
                if Date().timeIntervalSince(runningSince!) > 0.4 { return }
            case .stopped, .failed:
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// 机器可读状态（CLI status / start --wait 消费）
    private func statusReport() -> String {
        gate.refreshStatus()   // 服务探测 + 实际闸读数 + daemon desired（只读）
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
        lines.append("sleep_guard=\(gate.actualGate ? "on" : "off")")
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
        // 0.4.0 追加 5 行（旧字段与顺序不变）
        lines.append("gate_service=\(gate.serviceState.rawValue)")
        lines.append("gate_lease=\(gate.leaseHeld ? "held" : "none")")
        lines.append("gate_pending=\(gate.pendingLabel)")
        lines.append("gate_last_result=\(gate.lastResultLabel)")
        lines.append("gate_desired=\(gate.desiredLabel)")
        return lines.joined(separator: "\n")
    }

    // MARK: - 菜单（每次打开现算快照）

    /// 测试接缝：构造真实菜单对象供单测核对结构/勾选态与 action 路径（不弹菜单）
    func buildMenuForTesting() -> NSMenu { buildMenu() }

    private func buildMenu() -> NSMenu {
        gate.refreshActualGate()      // 实际闸读数实时刷新（不碰 lastError）
        login.syncStatus()            // 系统设置里改过登录项也能反映出来
        let currentRules = stopRules

        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(plain(phaseText))
        if case .failed(let message) = engine.phase {
            menu.addItem(caption(message))
        }
        if let message = login.lastError { menu.addItem(caption(message)) }
        if let message = gate.lastError ?? sleepGuard.lastError { menu.addItem(caption(message)) }
        if let reason = lastAutoStop {
            let human = lastAutoStopHuman ?? reason.rawValue
            menu.addItem(caption(lastStopWasPreflight ? "上次未开启：\(human)" : "上次自动停止：\(human)"))
        }
        if engine.isProtecting, let deadline = countdownDeadline {
            let remain = max(0, Int(deadline - ProcessInfo.processInfo.systemUptime))
            menu.addItem(caption("倒计时剩余：\(remain / 60) 分 \(remain % 60) 秒"))
        }
        if gate.actualGate {
            menu.addItem(caption("系统级禁睡：开"))
            // 两种异常残留给恢复出口：插电档本不该有闸；保活没在跑时闸该随保活已经撤掉
            if keepAliveMode == .plugged || !keepAliveOn {
                menu.addItem(caption("⚠ 系统级禁睡仍开着（合盖不睡但屏幕会亮着）"))
                let restore = NSMenuItem(title: "恢复系统睡眠默认", action: #selector(disableSleepGuard), keyEquivalent: "")
                restore.target = self
                restore.isEnabled = !gate.isApplying
                menu.addItem(restore)
                if gate.isApplying { menu.addItem(caption("等待管理员确认…")) }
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
        let batteryTitle = gate.serviceState == .ready ? "任何情况都不睡（开关免密）" : "任何情况都不睡（开关时需授权）"
        let batteryItem = NSMenuItem(title: batteryTitle,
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

        menu.addItem(buildGateServiceRoot())
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 ClamAwake", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        menu.addItem(caption("ClamAwake v0.4.1"))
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

    /// 切换档位（菜单路径）：确认/撤闸/补闸与失败回退全部由 GateController 处理；
    /// 成功才写 mode（mode 取消/失败 = 整个换档不生效，修掉 0.3.11 的半状态）。
    @objc private func choosePluggedMode() {
        gate.requestMode(.plugged, source: .menu)
        refreshIcon()
    }

    @objc private func chooseBatteryMode() {
        gate.requestMode(.battery, source: .menu)
        refreshIcon()
    }

    // MARK: - 掌闸服务子菜单（状态 + 安装/修复/卸载）

    private func buildGateServiceRoot() -> NSMenuItem {
        let root = NSMenuItem(title: "掌闸服务", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        switch gate.serviceState {
        case .ready:
            sub.addItem(caption("掌闸服务：就绪（开关免密）"))
            addGateServiceAction(to: sub, title: "修复掌闸服务（重新授权）…", action: #selector(repairGateService))
            addGateServiceAction(to: sub, title: "卸载掌闸服务（恢复密码授权）…", action: #selector(uninstallGateService))
        case .notInstalled:
            sub.addItem(caption("当前：管理员密码授权（未安装掌闸服务）"))
            addGateServiceAction(to: sub, title: "安装掌闸服务（一次授权，之后开关免密）…", action: #selector(installGateService))
        case .unavailable:
            sub.addItem(caption("掌闸服务异常（回退管理员密码）；建议重新安装/修复…"))
            addGateServiceAction(to: sub, title: "修复掌闸服务（重新授权）…", action: #selector(repairGateService))
            addGateServiceAction(to: sub, title: "卸载掌闸服务（恢复密码授权）…", action: #selector(uninstallGateService))
        case .mismatch:
            sub.addItem(caption("掌闸服务版本不匹配（回退管理员密码）；请修复/重装…"))
            addGateServiceAction(to: sub, title: "修复掌闸服务（重新授权）…", action: #selector(repairGateService))
            addGateServiceAction(to: sub, title: "卸载掌闸服务（恢复密码授权）…", action: #selector(uninstallGateService))
        }
        root.submenu = sub
        return root
    }

    private func addGateServiceAction(to menu: NSMenu, title: String, action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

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
        gate.requestMode(.battery, source: .menu)
        refreshIcon()
    }

    @objc private func openLoginItemsSettings() {
        NSWorkspace.shared.open(LoginItemManager.loginItemsSettingsURL)
    }

    /// 残留出口：单独关闭系统级防睡（插电档而闸仍开、或保活已停而闸仍开时出现在菜单里——撤闸被取消/异常遗留）
    @objc private func disableSleepGuard() {
        gate.clearResidualGate(source: .menu)
    }

    // MARK: - 掌闸服务菜单动作（菜单点击即用户在场：直接管理员授权，不走两拍/确认窗）

    @objc private func installGateService() {
        gate.installService(repair: false)
    }

    @objc private func repairGateService() {
        gate.installService(repair: true)
    }

    @objc private func uninstallGateService() {
        gate.uninstallService()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
