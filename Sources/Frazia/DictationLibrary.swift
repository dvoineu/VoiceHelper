import AppKit
import Combine

/// MainActor presentation; SessionStore owns all disk/crypto work.
@MainActor
final class DictationLibrary: ObservableObject {
    let store: SessionStore?
    private let persistSettings: Bool
    @Published private(set) var records: [SavedDictation] = []
    @Published private(set) var retention: DictationRetention
    @Published var warning: String?
    @Published var error: String?
    @Published var notice: String?
    private var expiryTimer: Timer?

    init(store: SessionStore?, persistSettings: Bool = false) {
        self.persistSettings = persistSettings
        self.store = store; retention = store?.initialRetention ?? .off
        if store != nil { Task { await refresh() } }
        if persistSettings {
            expiryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh() }
            }
        }
    }

    deinit { expiryTimer?.invalidate() }

    func refresh() async {
        guard let store else { return }
        do {
            records = try await store.list()
            let warnings = await store.warnings()
            if let first = warnings.first ?? records.compactMap(\.storageWarning).first { warning = first }
        } catch { self.error = (error as? SessionStoreError ?? .unavailable).localizedDescription }
    }

    func begin(_ id: UUID, config: SavedRecognitionConfig) async throws {
        guard let store else { return }
        let row = try await store.begin(id: id, config: config)
        if let storageWarning = row.storageWarning { warning = storageWarning }
        await refresh()
    }

    func finishAudio(_ id: UUID, recording: AudioRecorder.Recording, lease: SessionLease? = nil) async throws {
        guard let store else { return }
        let row = try await store.finishAudio(id, recording: recording, lease: lease)
        if let storageWarning = row.storageWarning { warning = storageWarning }
    }

    func recognizing(_ id: UUID, lease: SessionLease? = nil) async throws {
        guard let store else { return }
        _ = try await store.markRecognizing(id, lease: lease); await refresh()
    }

    func save(_ id: UUID, raw: String, text: String, keepAudio: Bool = false, needsReview: Bool = false, lease: SessionLease? = nil) async throws {
        guard let store else { return }
        let row = try await store.saveTranscript(id, raw: raw, text: text, keepAudio: keepAudio, needsReview: needsReview, lease: lease)
        if let storageWarning = row.storageWarning { warning = storageWarning }
        await refresh()
    }

    func finish(_ id: UUID, insertionRequested: Bool, lease: SessionLease? = nil) async {
        await store?.release(id, insertionRequested: insertionRequested, lease: lease)
        await refresh()
    }

    func recordInsertion(_ id: UUID, outcome: InsertionOutcome, lease: SessionLease?) async throws {
        try await store?.recordInsertion(id, outcome: outcome, lease: lease)
        await refresh()
    }

    func failed(_ id: UUID, recording: AudioRecorder.Recording? = nil, code: String, cancelled: Bool = false, interrupted: Bool = false,
                insertionOutcome: InsertionOutcome? = nil) {
        store?.endFailure(id, recording: recording, code: code, cancelled: cancelled, interrupted: interrupted, insertionOutcome: insertionOutcome)
        Task { await refresh() }
    }

    func discardRecording(_ id: UUID) {
        store?.discardRecording(id)
        Task { await refresh() }
    }

    func delete(_ id: UUID) async {
        do { try await store?.delete(id); await refresh() }
        catch { self.error = (error as? SessionStoreError ?? .deletionFailed).localizedDescription }
    }

    func changeRetention(_ value: DictationRetention) async {
        do {
            try await store?.changeRetention(value)
            retention = value
            if persistSettings { UserDefaults.standard.set(value.rawValue, forKey: "dictationRetention") }
            error = nil; warning = nil; await refresh()
        } catch { self.error = (error as? SessionStoreError ?? (value == .off ? .deletionFailed : .unavailable)).localizedDescription }
    }

    /// The newest dictation with text, whatever its insertion status.
    nonisolated static func latest(in records: [SavedDictation]) -> SavedDictation? {
        records.filter { $0.bestText != nil }.max { $0.createdAt < $1.createdAt }
    }
    var latest: SavedDictation? { Self.latest(in: records) }

    func setTargetApp(_ id: UUID, app: TargetApp) async {
        await store?.setTargetApp(id, app: app); await refresh()
    }

    func recordRepeatPaste(_ id: UUID, outcome: InsertionOutcome) async {
        await store?.recordRepeatPaste(id, outcome: outcome); await refresh()
    }

    func copyText(_ record: SavedDictation) async {
        guard let text = record.bestText else { return }
        do {
            let snapshot = try await PasteboardSnapshot.capture(pasteboard: .general)
            try Task.checkCancellation()
            try ClipboardWriter.copy(text, to: .general, snapshot: snapshot)
            error = nil; notice = String(localized: "Text copied")
        }
        catch { self.error = String(localized: "Could not copy the text. Select it and copy it manually.") }
    }

    static func failureCode(_ error: Error, inserting: Bool = false) -> String {
        if inserting { return "insertion" }
        if case TranscriptionError.http(let status, _) = error { return "http-\(status)" }
        if error is CancellationError { return "cancelled" }
        if error is TranscriptionTimeout { return "timeout" }
        if let recorder = error as? AudioRecorder.RecorderError { return recorder.code }
        if error is SessionStoreError { return "storage" }
        if error is ResourceLimitError { return "resource-limit" }
        if let speech = error as? SpeechRecognitionFailure { return speech.code }
        return "recognition"
    }
}
