import Foundation

enum SpeechRecognitionFailure: String, Error, LocalizedError, Sendable {
    case empty, noSpeech, lowSignal
    var code: String { "speech-" + rawValue }
    var errorDescription: String? {
        switch self {
        case .empty: return String(localized: "No text was recognized. Audio is available in Dictations.")
        case .noSpeech: return String(localized: "Speech was not detected. Audio is available in Dictations.")
        case .lowSignal: return String(localized: "The recording is very quiet. Audio is available in Dictations.")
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
