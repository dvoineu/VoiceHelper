import Foundation

/// What this Mac is, as far as picking a local Whisper model is concerned.
struct MacHardware: Equatable {
    let chipName: String      // e.g. "Apple M2 Pro" or "Intel Core i7"
    let isAppleSilicon: Bool
    let memoryGB: Int

    static let current: MacHardware = {
        let brand = sysctlString("machdep.cpu.brand_string") ?? ""
        // hw.optional.arm64 is 1 on Apple Silicon even when running under Rosetta.
        let arm64 = sysctlInt("hw.optional.arm64") == 1
        let bytes = ProcessInfo.processInfo.physicalMemory
        let gb = Int((Double(bytes) / 1_073_741_824).rounded())
        return MacHardware(chipName: displayName(brand: brand, isAppleSilicon: arm64), isAppleSilicon: arm64, memoryGB: gb)
    }()

    static func displayName(brand: String, isAppleSilicon: Bool) -> String {
        if isAppleSilicon {
            return brand.hasPrefix("Apple") ? brand : "Apple Silicon"
        }
        // "Intel(R) Core(TM) i7-8850H CPU @ 2.60GHz" -> "Intel Core i7"
        let cleaned = brand.replacingOccurrences(of: "(R)", with: "").replacingOccurrences(of: "(TM)", with: "")
        if let range = cleaned.range(of: #"Core i\d"#, options: .regularExpression) {
            return "Intel " + String(cleaned[range])
        }
        return "Intel"
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    private static func sysctlInt(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}

/// Static "which local model fits this Mac" lookup. No benchmarks, no downloads.
///
/// Based on public whisper.cpp figures (memory: small ~0.85 GB, large-v3-turbo ~2.3 GB;
/// speed: turbo runs at roughly 0.15-0.3x real time on M1-M3 with Metal, ~0.6x on an
/// Intel i7 CPU). The app never switches engines on its own: for Intel Macs the reason
/// only mentions that a cloud engine is faster.
struct ModelRecommendation: Equatable {
    let modelID: String
    let reason: String

    /// Apple Silicon with at least this much memory gets the most accurate model.
    static let turboMemoryGB = 16

    static func make(for hardware: MacHardware, language: String) -> ModelRecommendation {
        let english = language == "en"
        let mac = String(localized: "\(hardware.chipName), \(hardware.memoryGB) GB")
        guard hardware.isAppleSilicon else {
            return .init(
                modelID: "base",
                reason: String(localized: "\(mac): light model keeps dictation quick. Cloud engines are faster on Intel Macs.")
            )
        }
        if hardware.memoryGB >= turboMemoryGB {
            return .init(
                modelID: "large-v3-turbo",
                reason: String(localized: "\(mac): enough power for the most accurate model.")
            )
        }
        return .init(
            modelID: english ? "base" : "small",
            reason: english
                ? String(localized: "\(mac): fast model that leaves memory for other apps.")
                : String(localized: "\(mac): good accuracy for your language without slowing the Mac.")
        )
    }

    static func current(language: String) -> ModelRecommendation {
        make(for: .current, language: language)
    }
}
