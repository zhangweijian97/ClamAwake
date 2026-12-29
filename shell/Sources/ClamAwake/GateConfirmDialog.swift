// ClamAwake 开关免密 B — App 内确认窗（NSAlert，单窗替换 + 120s 超时）
// GPL-3.0，见仓库 LICENSE
//
// 形态：允许（默认 Return）/ 取消（Esc）；置前 + floating；120s 未选择=取消（结果 timeout）。
// 单窗替换：新请求到来 → abortModal 结束旧 runModal（旧结果 replaced），外层循环展示新请求；
// 不在旧模态里嵌套 runModal。程序化取消：前置条件失效 → cancelCurrent() 立刻以 cancelled 结束。
// 测试接缝：ConfirmationPresenting 协议 + 注入；TestEnvironment 的 CLAMAWAKE_TEST_GATE_CONFIRM=allow/cancel/timeout
// 时自动应答（仍走同一结果/日志/状态机分支，不弹真实窗口）。

import AppKit

enum GateConfirmAutoAnswer: String, Equatable {
    case allow
    case cancel
    case timeout

    static func fromTestEnvironment() -> GateConfirmAutoAnswer? {
        guard let raw = TestEnvironment.gateConfirm?.lowercased() else { return nil }
        switch raw {
        case "allow": return .allow
        case "cancel": return .cancel
        case "timeout": return .timeout
        default: return nil
        }
    }

    var result: GateConfirmResult {
        switch self {
        case .allow: return .allowed
        case .cancel: return .cancelled
        case .timeout: return .timeout
        }
    }
}

struct GateConfirmRequest: Equatable {
    let id: UUID
    let intent: GateIntent
    let command: GateCommand
    let requestText: String
    let source: GateSource

    init(id: UUID = UUID(), intent: GateIntent, requestText: String? = nil, source: GateSource = .cli) {
        self.id = id
        self.intent = intent
        self.command = intent.command
        self.requestText = requestText ?? intent.requestText
        self.source = source
    }

    var action: String { intent.kind.rawValue }
}

protocol ConfirmationPresenting: AnyObject {
    /// 展示一个确认请求；若已有窗口，旧请求以 replaced 结束、新请求替换展示。
    func present(_ request: GateConfirmRequest, completion: @escaping (GateConfirmResult) -> Void)
    /// 程序化取消当前确认窗（前置条件失效）：以 cancelled 结束并关闭。
    func cancelCurrent()
}

final class GateConfirmDialog: NSObject, ConfirmationPresenting {
    static let timeout: TimeInterval = 120

    private let autoAnswer: GateConfirmAutoAnswer?
    private var current: GateConfirmRequest?
    private var currentCompletion: ((GateConfirmResult) -> Void)?
    private var pending: (request: GateConfirmRequest, completion: (GateConfirmResult) -> Void)?
    private var running = false
    private var abortReason: GateConfirmResult = .cancelled

    init(autoAnswer: GateConfirmAutoAnswer? = GateConfirmAutoAnswer.fromTestEnvironment()) {
        self.autoAnswer = autoAnswer
        super.init()
    }

    func present(_ request: GateConfirmRequest, completion: @escaping (GateConfirmResult) -> Void) {
        if let autoAnswer {
            // 测试自动应答：与真实窗口同一结果分支；异步一拍（与真实窗口的模态循环不阻塞控制通道一致）
            let result = autoAnswer.result
            DispatchQueue.main.async { completion(result) }
            return
        }
        if running {
            // 替换：旧窗由 abortModal 结束（replaced），新请求待外层循环展示
            pending = (request, completion)
            abortReason = .replaced
            NSApp.abortModal()
            return
        }
        run(request, completion)
    }

    func cancelCurrent() {
        guard running else { return }
        pending = nil
        abortReason = .cancelled
        NSApp.abortModal()
    }

    // MARK: 外层循环（非阻塞式模态循环：abortModal 返回后展示下一个）

    private func run(_ request: GateConfirmRequest, _ completion: @escaping (GateConfirmResult) -> Void) {
        running = true
        current = request
        currentCompletion = completion
        while let request = current, let completion = currentCompletion {
            current = nil
            currentCompletion = nil
            let result = presentAlert(for: request)
            completion(result)
            if let next = pending {
                pending = nil
                current = next.request
                currentCompletion = next.completion
            }
        }
        running = false
    }

    private final class TimeoutFlag {
        var fired = false
    }

    private func presentAlert(for request: GateConfirmRequest) -> GateConfirmResult {
        abortReason = .cancelled
        let copy = GatePolicy.confirmCopy(for: request.intent)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = copy.title
        alert.informativeText = copy.message
        alert.addButton(withTitle: "允许")
        alert.addButton(withTitle: "取消")
        if alert.buttons.count > 1 {
            alert.buttons[1].keyEquivalent = "\u{1b}"
            alert.buttons[1].keyEquivalentModifierMask = []
        }
        let window = alert.window
        window.level = .floating
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let flag = TimeoutFlag()
        let timer = Timer(timeInterval: Self.timeout, repeats: false) { [weak self, weak alert] _ in
            flag.fired = true
            self?.abortReason = .timeout
            if alert != nil { NSApp.abortModal() }
        }
        RunLoop.main.add(timer, forMode: .common)
        let response = alert.runModal()
        timer.invalidate()

        if flag.fired || abortReason == .timeout { return .timeout }
        if abortReason == .replaced { return .replaced }
        if response == .alertFirstButtonReturn { return .allowed }
        return .cancelled
    }
}

extension GateConfirmDialog {
    /// 卸载前的普通提示窗（非 CLI 确认；菜单点击即在用户在场）。返回 true=允许。
    static func confirmUninstallAlert() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "卸载掌闸服务并恢复密码授权？"
        alert.informativeText = "卸载将关闭当前电池档保活并撤闸；之后电池档开关需要管理员密码。"
        alert.addButton(withTitle: "继续卸载")
        alert.addButton(withTitle: "取消")
        if alert.buttons.count > 1 { alert.buttons[1].keyEquivalent = "\u{1b}" }
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
