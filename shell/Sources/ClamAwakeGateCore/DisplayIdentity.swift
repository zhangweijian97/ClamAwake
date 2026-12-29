// DisplayIdentity — ClamAwake 虚拟屏身份三元组的唯一事实源（vd-engine 与单测共用）。
// vd-engine 构建时把本文件与 src/vd-engine.swift 一并 swiftc 编进同一模块（见 scripts/build-app.sh）。
import Foundation

/// 本引擎的显示身份 vendor 标记（"KYA"）。
public let clamAwakeVendorID: UInt32 = 0x4B5941

/// macOS 显示身份三元组：vendor + product + serial 共同决定系统侧的「同一块显示器」。
public struct ClamAwakeDisplayIdentity: Equatable {
    public let vendorID: UInt32
    public let productID: UInt32
    public let serialNumber: UInt32
}

/// 由逻辑分辨率派生稳定的虚拟屏身份。
/// 0.4.1 起 serial 必须稳定：ColorSync 按 vendor+product+serial 识别显示器身份，
/// serial 随机（≤0.4.0）会让每次建屏都是新身份，/Library/ColorSync/Profiles/Displays/
/// 随之每次新增一个 ICC profile 并累积，最终 colorsyncd/colorsync.displayservices 高 CPU。
/// serial 从 productID 派生（非 0、同尺寸恒定）：身份仍随 productID（编码了尺寸）按尺寸区分。
public func clamAwakeDisplayIdentity(logicalWidth: Int, logicalHeight: Int) -> ClamAwakeDisplayIdentity {
    let productID = (UInt32(2) << 24) | (UInt32(logicalWidth & 0xFFF) << 12) | UInt32(logicalHeight & 0xFFF)
    // 评审 M-2（仅记录不修）：serial=productID 低 16 位，宽/高被 12 位掩码截断的尺寸对
    // （如 4096/8192 档）可能碰撞——0.4.0 起 productID 编码即如此，当前支持的尺寸档用不到；
    // 未来引入 >4095 尺寸时须先重排 productID 编码。
    let serialNumber = max(productID & 0xFFFF, 1)
    return ClamAwakeDisplayIdentity(vendorID: clamAwakeVendorID, productID: productID, serialNumber: serialNumber)
}
