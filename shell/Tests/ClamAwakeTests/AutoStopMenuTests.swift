import XCTest
import AppKit
@testable import ClamAwake

/// 自动停止子菜单：真实 NSMenu 结构 / 勾选态 / action 动作路径（不弹菜单、不碰系统闸）
final class AutoStopMenuTests: XCTestCase {
    private let keys = [
        StopRules.Key.batteryEnabled, StopRules.Key.batteryPercent,
        StopRules.Key.thermalEnabled, StopRules.Key.countdownMinutes,
    ]

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: StopRules.Key.batteryEnabled)
        defaults.set(20, forKey: StopRules.Key.batteryPercent)
        defaults.set(true, forKey: StopRules.Key.thermalEnabled)
        defaults.set(0, forKey: StopRules.Key.countdownMinutes)
    }

    override func tearDown() {
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        super.tearDown()
    }

    private func autoStopSubmenu(_ controller: StatusBarController) -> NSMenu? {
        controller.buildMenuForTesting().items.first { $0.title == "自动停止" }?.submenu
    }

    private func trigger(_ item: NSMenuItem?) {
        guard let item, let action = item.action else { XCTFail("菜单项缺 action"); return }
        _ = item.target?.perform(action, with: item)
    }

    func testSubmenuStructureAndDefaultChecks() {
        let controller = StatusBarController()
        guard let sub = autoStopSubmenu(controller) else { XCTFail("缺「自动停止」子菜单"); return }
        XCTAssertEqual(sub.items.map(\.title), [
            "电量低时停止（仅用电池时）", "停止电量", "过热时停止", "倒计时",
        ])
        XCTAssertEqual(sub.items[0].state, .on)
        let percentItems = sub.items[1].submenu?.items ?? []
        XCTAssertEqual(percentItems.map(\.title), StopRules.batteryPresets.map { "\($0)%" })
        XCTAssertEqual(percentItems.first { $0.title == "20%" }?.state, .on)
        XCTAssertEqual(percentItems.filter { $0.state == .on }.count, 1)
        XCTAssertEqual(sub.items[2].state, .on)
        let countdownItems = sub.items[3].submenu?.items ?? []
        XCTAssertEqual(countdownItems.map(\.title), ["关闭", "15 分钟", "30 分钟", "60 分钟", "120 分钟"])
        XCTAssertEqual(countdownItems.first { $0.title == "关闭" }?.state, .on)
    }

    func testActionsMutateConfigAndMenuReflects() {
        let controller = StatusBarController()
        guard let sub = autoStopSubmenu(controller) else { XCTFail("缺「自动停止」子菜单"); return }

        // 过热停止 toggle → 配置关，新菜单取消勾选
        trigger(sub.items[2])
        XCTAssertFalse(UserDefaults.standard.bool(forKey: StopRules.Key.thermalEnabled))
        let afterThermal = autoStopSubmenu(controller)!
        XCTAssertEqual(afterThermal.items[2].state, .off)

        // 倒计时 30 分钟 → 配置 30，新菜单 30 分钟勾选
        let thirty = afterThermal.items[3].submenu?.items.first { $0.title == "30 分钟" }
        trigger(thirty)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: StopRules.Key.countdownMinutes), 30)
        let afterCountdown = autoStopSubmenu(controller)!
        XCTAssertEqual(afterCountdown.items[3].submenu?.items.first { $0.title == "30 分钟" }?.state, .on)
        XCTAssertEqual(afterCountdown.items[3].submenu?.items.filter { $0.state == .on }.count, 1)

        // 停止电量 30% → 阈值 30 且自动打开电池规则
        trigger(afterCountdown.items[1].submenu?.items.first { $0.title == "30%" })
        XCTAssertEqual(UserDefaults.standard.integer(forKey: StopRules.Key.batteryPercent), 30)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: StopRules.Key.batteryEnabled))

        // 再点电量开关 → 规则关
        let afterPercent = autoStopSubmenu(controller)!
        trigger(afterPercent.items[0])
        XCTAssertFalse(UserDefaults.standard.bool(forKey: StopRules.Key.batteryEnabled))
        XCTAssertEqual(autoStopSubmenu(controller)!.items[0].state, .off)
    }

    func testCustomCountdownAppearsChecked() {
        UserDefaults.standard.set(45, forKey: StopRules.Key.countdownMinutes)
        let controller = StatusBarController()
        guard let sub = autoStopSubmenu(controller) else { XCTFail("缺「自动停止」子菜单"); return }
        let items = sub.items[3].submenu?.items ?? []
        XCTAssertTrue(items.contains { $0.title == "45 分钟" && $0.state == .on })
        XCTAssertEqual(items.filter { $0.state == .on }.count, 1)
    }
}
