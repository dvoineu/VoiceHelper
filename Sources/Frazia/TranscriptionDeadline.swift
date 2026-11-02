import Foundation

struct NetworkDeadlines: Sendable {
    var connection: TimeInterval = 15
    var idle: TimeInterval = 30
    var overall: TimeInterval = 120
}

enum TranscriptionTimeout: Error, LocalizedError {
    case connection, idle, overall, finalization, local

    var errorDescription: String? {
        switch self {
        case .connection: return String(localized: "Could not connect in time. Check your connection and start dictation again.")
        case .idle: return String(localized: "The transcription service stopped responding. Start dictation again.")
        case .overall, .local: return String(localized: "Transcription timed out. Start dictation again.")
        case .finalization: return String(localized: "Transcription timed out while finishing. Start dictation again.")
        }
    }
}

/// A Swift waiter can finish before native code returns. The worker retains this
/// object (and its callback pointer) until whisper_full exits. Only the serial
/// engine queue may release the C context; cancellation never frees native state.
final class InferenceJob: @unchecked Sendable {
    private let onEncoderBegin: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var result: Result<String, Error>?
    private var stopReason: Error?
    private var continuation: CheckedContinuation<String, Error>?
    private var deadline: DispatchWorkItem?

    init(onEncoderBegin: (@Sendable () -> Void)? = nil) { self.onEncoderBegin = onEncoderBegin }
    func encoderWillBegin() -> Bool { onEncoderBegin?(); return !shouldAbort }

    var shouldAbort: Bool { lock.withLock { stopReason != nil } }

    func checkCancellation() throws {
        if let error = lock.withLock({ stopReason }) { throw error }
    }

    func install(_ continuation: CheckedContinuation<String, Error>) {
        let result = lock.withLock { () -> Result<String, Error>? in
            if let result { return result }
            self.continuation = continuation
            return nil as Result<String, Error>?
        }
        if let result { continuation.resume(with: result) }
    }

    func armDeadline(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.cancel(TranscriptionTimeout.local) }
        let active = lock.withLock {
            guard result == nil else { return false }
            deadline = item
            return true
        }
        if active { DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: item) }
    }

    func cancel(_ reason: Error = CancellationError()) { resolve(.failure(reason), stopReason: reason) }
    func complete(_ result: Result<String, Error>) { resolve(result, stopReason: nil) }

    private func resolve(_ value: Result<String, Error>, stopReason: Error?) {
        let waiter: CheckedContinuation<String, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = value
            self.stopReason = stopReason
            deadline?.cancel()
            deadline = nil
            let waiter = continuation
            continuation = nil
            return waiter
        }
        waiter?.resume(with: value)
    }
}
