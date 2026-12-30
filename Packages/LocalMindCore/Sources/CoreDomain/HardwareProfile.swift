import Foundation
import Metal

public struct HardwareProfile: Codable, Sendable, Equatable {
    public var totalMemoryBytes: Int64
    public var usableVRAMBytes: Int64
    public var cpuBrand: String
    public var isAppleSilicon: Bool

    public init(
        totalMemoryBytes: Int64,
        usableVRAMBytes: Int64,
        cpuBrand: String,
        isAppleSilicon: Bool
    ) {
        self.totalMemoryBytes = totalMemoryBytes
        self.usableVRAMBytes = usableVRAMBytes
        self.cpuBrand = cpuBrand
        self.isAppleSilicon = isAppleSilicon
    }

    /// Safe maximum GGUF file size after reserving macOS WindowServer/OS overhead + KV cache headroom.
    public var safeModelBudgetBytes: Int64 {
        let gb: Double = 1_073_741_824
        let totalGB = Double(totalMemoryBytes) / gb
        if totalGB <= 9.0 {
            // On an 8 GB Mac, macOS + apps need ~3.1 GB; models > 4.8 GB cause swap thrashing.
            return min(usableVRAMBytes, Int64(4.8 * gb))
        } else if totalGB <= 18.0 {
            return min(usableVRAMBytes, Int64(10.2 * gb))
        }
        return Int64(Double(usableVRAMBytes) * 0.88)
    }

    public func fit(for modelSizeBytes: Int64) -> HardwareFit {
        let budget = safeModelBudgetBytes
        guard budget > 0 else { return .unknown }
        let ratio = Double(modelSizeBytes) / Double(budget)
        if ratio <= 0.72 { return .comfortable }
        if ratio <= 0.98 { return .tight }
        return .risky
    }

    public static func detect() -> HardwareProfile {
        var memsize: Int64 = 0
        var size = MemoryLayout<Int64>.size
        sysctlbyname("hw.memsize", &memsize, &size, nil, 0)

        var brandChars = [CChar](repeating: 0, count: 256)
        var brandSize = brandChars.count
        sysctlbyname("machdep.cpu.brand_string", &brandChars, &brandSize, nil, 0)
        let brand = String(decoding: brandChars.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)

        var archRaw = [CChar](repeating: 0, count: 256)
        var archSize = archRaw.count
        sysctlbyname("hw.machine", &archRaw, &archSize, nil, 0)
        let machine = String(decoding: archRaw.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)

        let isApple = machine.hasPrefix("arm64") || brand.contains("Apple")
        var vram = memsize
        if isApple, let device = MTLCreateSystemDefaultDevice() {
            vram = Int64(device.recommendedMaxWorkingSetSize)
        }

        return HardwareProfile(
            totalMemoryBytes: memsize,
            usableVRAMBytes: vram,
            cpuBrand: brand.isEmpty ? machine : brand,
            isAppleSilicon: isApple
        )
    }
}
