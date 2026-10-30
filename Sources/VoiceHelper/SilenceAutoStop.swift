import Foundation

/// "Stop after a pause": Off by default.
enum AutoStopDelay: Double, CaseIterable, Identifiable, Sendable {
    case off = 0, short = 1.5, medium = 2, long = 3
    var id: Double { rawValue }
    var title: String {
        switch self {
        case .off: return String(localized: "Off")
        case .short: return String(localized: "1.5 seconds")
        case .medium: return String(localized: "2 seconds")
        case .long: return String(localized: "3 seconds")
        }
    }
}

/// Cheap online pause detection on the recorder's input levels (smoothed
/// energy against an adaptive noise floor). Never stops before speech was
/// heard; the final speech check is still done by `SpeechDetector`.
struct SilenceAutoStop: Equatable {
    enum Decision: Equatable {
        case listening
        /// Remaining part of the countdown, 1 → 0.
        case countdown(Double)
        case stop
    }

    static let countdownDuration: TimeInterval = 0.7
    /// Speech must last this long before a pause counts.
    static let minimumSpeech: TimeInterval = 0.15
    static let minimumSpeechLevel: Float = 0.06
    static let floorMultiplier: Float = 3

    let silence: TimeInterval
    private(set) var noiseFloor: Float = 0.02
    private(set) var heardSpeech = false
    private var smoothed: Float = 0
    private var speechSince: TimeInterval?
    private var quietSince: TimeInterval?

    init(silence: TimeInterval) { self.silence = silence }

    var threshold: Float { max(Self.minimumSpeechLevel, noiseFloor * Self.floorMultiplier) }

    mutating func feed(_ level: Float, at time: TimeInterval) -> Decision {
        let value = level.isFinite ? min(1, max(0, level)) : 0
        // Fast attack, slower release, so syllable gaps do not read as pauses.
        smoothed += (value - smoothed) * (value > smoothed ? 0.6 : 0.3)
        // Speech must be loud for a while on raw levels, so a click whose
        // smoothed tail lingers is not taken for speech.
        if value > threshold {
            let start = speechSince ?? time
            speechSince = start
            if time - start >= Self.minimumSpeech { heardSpeech = true }
        } else {
            speechSince = nil
        }
        if smoothed > threshold {
            quietSince = nil
            return .listening
        }
        // The floor follows a steady background (fan, café) slowly upwards,
        // and quickly down; it never learns from speech.
        noiseFloor += (smoothed - noiseFloor) * (smoothed < noiseFloor ? 0.3 : 0.02)
        guard heardSpeech else { return .listening }
        let start = quietSince ?? time
        quietSince = start
        let quiet = time - start
        if quiet >= silence { return .stop }
        let remaining = silence - quiet
        return remaining <= Self.countdownDuration ? .countdown(remaining / Self.countdownDuration) : .listening
    }
}
