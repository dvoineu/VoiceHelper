import Foundation

enum ResourceLimits {
    static let recordingSamples = 600 * 16000
    static let convertedBlockFrames = 65536
    static let httpResponseBytes = 1024 * 1024
}

struct StreamQueueLimits: Sendable {
    var maxBytes = 512 * 1024
    var maxChunkBytes = 64 * 1024
    var maxAge: TimeInterval = 5
    var maxChunks = 128
}

enum ResourceLimitError: LocalizedError, Equatable {
    case streamBacklog, responseSize, inferenceBusy
    var errorDescription: String? {
        switch self {
        case .streamBacklog: return String(localized: "Audio could not be sent fast enough. Dictation stopped. Available audio is in Dictations; use Recognize Again to recover it.")
        case .responseSize: return String(localized: "The transcription response exceeded the size limit. Available audio is in Dictations.")
        case .inferenceBusy: return String(localized: "Local recognition is busy finishing earlier work. Try again shortly.")
        }
    }
}

