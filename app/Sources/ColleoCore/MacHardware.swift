import Foundation

/// What this Mac can run by itself: read once, for the model wizard.
public struct MacHardware: Equatable, Sendable {
    public var chip: String
    public var appleSilicon: Bool
    public var memoryGB: Int
    public var freeDiskGB: Double

    public init(chip: String, appleSilicon: Bool, memoryGB: Int, freeDiskGB: Double) {
        self.chip = chip
        self.appleSilicon = appleSilicon
        self.memoryGB = memoryGB
        self.freeDiskGB = freeDiskGB
    }

    /// Every Mac with an Apple chip has a Neural Engine; Intel Macs have none.
    public var neuralEngine: Bool { appleSilicon }

    public static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> MacHardware {
        var arm: Int32 = 0, size = MemoryLayout<Int32>.size
        let known = sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0) == 0
        let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return .init(chip: text("machdep.cpu.brand_string") ?? "This Mac", appleSilicon: known && arm == 1,
                     memoryGB: Int((ProcessInfo.processInfo.physicalMemory + (1 << 29)) >> 30),
                     freeDiskGB: Double(free ?? 0) / 1e9)
    }

    static func text(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }
}
