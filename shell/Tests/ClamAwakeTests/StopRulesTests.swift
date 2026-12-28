import XCTest
@testable import ClamAwake

final class StopRulesTests: XCTestCase {
    private func sample(
        onBattery: Bool = false,
        percent: Int? = 80,
        thermal: ThermalLevel = .nominal,
        now: TimeInterval = 1_000,
        deadline: TimeInterval? = nil
    ) -> StopSample {
        StopSample(onBattery: onBattery, batteryPercent: percent, thermal: thermal,
                   now: now, countdownDeadline: deadline)
    }

    // MARK: 电量阈值

    func testBatteryTriggersAtOrBelowThreshold() {
        let rules = StopRules() // 默认 20%，开
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: 20)), .battery)
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: 19)), .battery)
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: 21)))
    }

    func testBatteryIgnoresACAndUnknownPercent() {
        let rules = StopRules()
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: false, percent: 5)))
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: nil)))
    }

    func testBatteryRespectsDisabledAndCustomThreshold() {
        var rules = StopRules()
        rules.batteryStopEnabled = false
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: 5)))
        rules.batteryStopEnabled = true
        rules.batteryStopPercent = 35
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: 35)), .battery)
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(onBattery: true, percent: 36)))
    }

    // MARK: 热压力

    func testThermalTriggersAtSeriousAndCritical() {
        let rules = StopRules()
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(thermal: .nominal)))
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(thermal: .fair)))
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(thermal: .serious)), .thermal)
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(thermal: .critical)), .thermal)
    }

    func testThermalDisabled() {
        var rules = StopRules()
        rules.thermalStopEnabled = false
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(thermal: .critical)))
    }

    // MARK: 倒计时

    func testCountdownBoundaryAndAbsent() {
        let rules = StopRules(countdownMinutes: 30)
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(now: 1_000, deadline: 1_800)))
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(now: 1_799.9, deadline: 1_800)))
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(now: 1_800, deadline: 1_800)), .countdown)
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: sample(now: 2_000, deadline: 1_800)), .countdown)
        // deadline 缺席（配置为倒计时关闭时的常态）不触发
        XCTAssertNil(StopPolicy.evaluate(rules: rules, sample: sample(now: 2_000, deadline: nil)))
    }

    // MARK: 顺序

    func testPriorityThermalThenCountdownThenBattery() {
        let rules = StopRules(countdownMinutes: 1)
        let all = sample(onBattery: true, percent: 5, thermal: .serious, now: 2_000, deadline: 1_000)
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: all), .thermal)
        let countdownAndBattery = sample(onBattery: true, percent: 5, thermal: .fair, now: 2_000, deadline: 1_000)
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: countdownAndBattery), .countdown)
        let batteryOnly = sample(onBattery: true, percent: 5, thermal: .fair, now: 500, deadline: 1_000)
        XCTAssertEqual(StopPolicy.evaluate(rules: rules, sample: batteryOnly), .battery)
    }

    // MARK: 配置装载 / 校验

    func testValidationAndClamp() {
        XCTAssertTrue(StopRules.validBatteryPercent(5))
        XCTAssertTrue(StopRules.validBatteryPercent(95))
        XCTAssertFalse(StopRules.validBatteryPercent(4))
        XCTAssertFalse(StopRules.validBatteryPercent(96))
        XCTAssertEqual(StopRules.clampedBatteryPercent(1), 5)
        XCTAssertEqual(StopRules.clampedBatteryPercent(200), 95)
        XCTAssertEqual(StopRules.clampedBatteryPercent(20), 20)
        XCTAssertTrue(StopRules.validCountdownMinutes(1))
        XCTAssertTrue(StopRules.validCountdownMinutes(1440))
        XCTAssertFalse(StopRules.validCountdownMinutes(0))
        XCTAssertFalse(StopRules.validCountdownMinutes(1441))
    }

    func testDefaultsWhenKeysMissing() {
        let suite = "ClamAwakeTests-defaults-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(StopRules.load(from: defaults), StopRules())
        let rules = StopRules()
        XCTAssertTrue(rules.batteryStopEnabled)
        XCTAssertEqual(rules.batteryStopPercent, 20)
        XCTAssertTrue(rules.thermalStopEnabled)
        XCTAssertEqual(rules.countdownMinutes, 0)
    }

    func testRoundTripAndClampOnLoad() {
        let suite = "ClamAwakeTests-roundtrip-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let custom = StopRules(batteryStopEnabled: false, batteryStopPercent: 37,
                               thermalStopEnabled: false, countdownMinutes: 45)
        custom.save(to: defaults)
        XCTAssertEqual(StopRules.load(from: defaults), custom)

        defaults.set(1, forKey: StopRules.Key.batteryPercent)
        defaults.set(-5, forKey: StopRules.Key.countdownMinutes)
        let loaded = StopRules.load(from: defaults)
        XCTAssertEqual(loaded.batteryStopPercent, 5)
        XCTAssertEqual(loaded.countdownMinutes, 0)
    }

    // MARK: 采样辅助函数（取整 / 环境变量解析）

    func testBatteryPercentFloorAndBounds() {
        XCTAssertEqual(SystemSampler.batteryPercent(current: 206, maximum: 1000), 20)
        XCTAssertEqual(SystemSampler.batteryPercent(current: 20, maximum: 100), 20)
        XCTAssertEqual(SystemSampler.batteryPercent(current: 21, maximum: 100), 21)
        XCTAssertEqual(SystemSampler.batteryPercent(current: 99, maximum: 100), 99)
        XCTAssertEqual(SystemSampler.batteryPercent(current: 0, maximum: 100), 0)
        XCTAssertNil(SystemSampler.batteryPercent(current: 1, maximum: 0))
        XCTAssertNil(SystemSampler.batteryPercent(current: 101, maximum: 100))
        XCTAssertNil(SystemSampler.batteryPercent(current: -1, maximum: 100))
    }

    func testBoolOverrideParsing() {
        XCTAssertEqual(SystemSampler.parseBoolOverride("1"), true)
        XCTAssertEqual(SystemSampler.parseBoolOverride("true"), true)
        XCTAssertEqual(SystemSampler.parseBoolOverride("0"), false)
        XCTAssertEqual(SystemSampler.parseBoolOverride("false"), false)
        XCTAssertNil(SystemSampler.parseBoolOverride(""))
        XCTAssertNil(SystemSampler.parseBoolOverride("bogus"))
    }
}
