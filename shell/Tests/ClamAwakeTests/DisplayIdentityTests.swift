import XCTest
@testable import ClamAwakeGateCore

/// 0.4.1（goal-9aba91）：虚拟屏身份三元组必须稳定——ColorSync 按 vendor+product+serial
/// 识别显示器身份，身份稳定才复用同一 ICC profile（随机 serial 曾累计 228 个泄漏文件）。
final class DisplayIdentityTests: XCTestCase {
    func testSameSizeTwiceYieldsIdenticalTriple() {
        let a = clamAwakeDisplayIdentity(logicalWidth: 1800, logicalHeight: 1169)
        let b = clamAwakeDisplayIdentity(logicalWidth: 1800, logicalHeight: 1169)
        XCTAssertEqual(a, b)
    }

    func testVendorIsEngineMarker() {
        XCTAssertEqual(clamAwakeDisplayIdentity(logicalWidth: 1800, logicalHeight: 1169).vendorID, clamAwakeVendorID)
        XCTAssertEqual(clamAwakeVendorID, 0x4B5941)  // "KYA"
    }

    func testSerialStableAndNonZero() {
        let id = clamAwakeDisplayIdentity(logicalWidth: 1920, logicalHeight: 1080)
        XCTAssertEqual(id.serialNumber, clamAwakeDisplayIdentity(logicalWidth: 1920, logicalHeight: 1080).serialNumber)
        XCTAssertNotEqual(id.serialNumber, 0)
    }

    func testDifferentSizesGetDifferentIdentities() {
        let a = clamAwakeDisplayIdentity(logicalWidth: 1800, logicalHeight: 1169)
        let b = clamAwakeDisplayIdentity(logicalWidth: 1920, logicalHeight: 1080)
        XCTAssertNotEqual(a.productID, b.productID)
        XCTAssertNotEqual(a.serialNumber, b.serialNumber)
    }
}
