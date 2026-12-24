import Foundation

enum SpeechRecognitionFailure: String, Error, LocalizedError, Sendable {
    case empty, noSpeech, lowSignal, invalid
    var code: String { "speech-" + rawValue }
    var errorDescription: String? {
        switch self {
        case .empty: return String(localized: "No text was recognized. Audio is available in Dictations.")
        case .noSpeech: return String(localized: "Speech was not detected. Audio is available in Dictations.")
        case .lowSignal: return String(localized: "The recording is very quiet. Audio is available in Dictations.")
        case .invalid: return String(localized: "The audio could not be read. Check your microphone and start a new dictation.")
        }
    }
    var recoveryHint: String {
        String(localized: "Check your microphone in Settings → Recognition, then use Recognize Again to recover the available audio.")
    }
    init?(code: String) {
        guard code.hasPrefix("speech-") else { return nil }
        self.init(rawValue: String(code.dropFirst(7)))
    }
}

struct SpeechRecognitionResult: Sendable {
    let text: String
    let requiresReview: Bool
}

@MainActor
enum SpeechRecognition {
    /// A replay is an explicit request to give ASR another chance. An existing
    /// live stream must be finalized once so its already available text is kept.
    static func perform(samples: [Float], provider: STTProvider, manualRetry: Bool = false,
                        alreadyStreaming: Bool = false,
                        assess: ([Float]) async throws -> SpeechAssessment = { try await SpeechDetector.shared.assess($0) },
                        transcribe: (SpeechAssessment) async throws -> String) async throws -> SpeechRecognitionResult {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw SpeechRecognitionFailure.empty }
        let assessment = try await assess(samples)
        try Task.checkCancellation()
        if ProcessInfo.processInfo.environment["VH_SPEECH_TRACE"] == "1" {
            log("speech-check: \(assessment.decision.rawValue); quiet=\(assessment.isQuiet)")
        }
        if assessment.decision == .nonSpeech, !manualRetry, !alreadyStreaming {
            throw assessment.isQuiet ? SpeechRecognitionFailure.lowSignal : SpeechRecognitionFailure.noSpeech
        }
        let raw = try await transcribe(assessment)
        try Task.checkCancellation()
        let text = clean(raw, provider: provider)
        guard !text.isEmpty else {
            throw assessment.isQuiet ? SpeechRecognitionFailure.lowSignal : SpeechRecognitionFailure.empty
        }
        return .init(text: text, requiresReview: assessment.decision != .speech)
    }

    static func clean(_ raw: String, provider: STTProvider) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A closed engine-specific set, not a regular expression over brackets.
        if provider == .local, text == "[BLANK_AUDIO]" { return "" }
        return text
    }

    static var reviewMessage: String {
        String(localized: "Speech could not be confirmed. Review the text in Dictations before copying it.")
    }
}
