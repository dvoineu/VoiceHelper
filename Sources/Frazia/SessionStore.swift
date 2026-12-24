import Foundation
import CryptoKit
import Darwin

enum SessionIOPoint: Sendable { case read, atomicWrite, afterAtomicWrite, append, afterAppend, remove }

/// All disk, crypto and mutable session state belong to queue. Audio callbacks
/// only admit bounded Data and enqueue it; they never wait for disk or Keychain.
final class SessionStore: @unchecked Sendable {
    let initialRetention: DictationRetention
    let directory: URL
    private let queue = DispatchQueue(label: "frazia.sessions", qos: .utility)
    private let admission = NSLock()
    private var pendingBytes = 0
    private var droppedAudio: Set<UUID> = [] // guarded by admission
    private let keyProvider: any SessionKeyProviding
    private let now: @Sendable () -> Date
    private let fault: @Sendable (SessionIOPoint, URL) throws -> Void
    private let maxBytes: Int
    // Owned by the serial session queue. Never persisted or trusted across launches.
    private var diskUsage: DiskUsage?
    private let maxAudioBytes: Int
    private let maxVolatileBytes: Int
    /// Memory-only history keeps at most this many dictations; the oldest
    /// finished ones are dropped first.
    let memoryRecordLimit: Int
    private var recordingReservations: [UUID: Int] = [:]
    private var retention: DictationRetention
    private var key: SymmetricKey?
    private var loaded = false
    private var rows: [UUID: SavedDictation] = [:]
    private var volatileAudio: [UUID: Data] = [:]
    private var buffers: [UUID: Data] = [:]
    private var active: Set<UUID> = []
    private var loadWarnings: [String] = []
    private var flushScheduled = false

    init(directory: URL, retention: DictationRetention = .off,
         keyProvider: any SessionKeyProviding = SystemSessionKey(),
         now: @escaping @Sendable () -> Date = { Date() },
         maxBytes: Int = 256 * 1024 * 1024, maxAudioBytes: Int = 64 * 1024 * 1024,
         maxVolatileBytes: Int = 64 * 1024 * 1024,
         memoryRecordLimit: Int = 50,
         fault: @escaping @Sendable (SessionIOPoint, URL) throws -> Void = { _, _ in }) {
        self.directory = directory; initialRetention = retention; self.retention = retention
        self.keyProvider = keyProvider; self.now = now; self.maxBytes = maxBytes
        self.maxAudioBytes = maxAudioBytes; self.fault = fault
        self.maxVolatileBytes = maxVolatileBytes
        self.memoryRecordLimit = max(1, memoryRecordLimit)
    }

    static func standard(retention: DictationRetention) -> SessionStore {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppIdentity.dictationsSubpath(), isDirectory: true)
        return SessionStore(directory: root, retention: retention)
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    func begin(id: UUID = UUID(), config: SavedRecognitionConfig) async throws -> SavedDictation {
        try await perform { [self] in
            var storageFailure: Error?
            do { try load(); try expire() } catch { storageFailure = error }
            guard rows[id] == nil, !active.contains(id) else { throw SessionStoreError.busy }
            if retention == .off { evictOldestInMemory(keeping: memoryRecordLimit - 1) }
            guard rows.count < 200 else { throw SessionStoreError.quota }
            // Reserve fallback RAM before AppState starts the microphone, even
            // with durable retention: disk/Keychain can fail during capture.
            let required = min(maxAudioBytes, ResourceLimits.recordingSamples * 2)
            let used = volatileAudio.values.reduce(0) { $0 + $1.count }
            guard used + reservedBytes() + required <= maxVolatileBytes else { throw SessionStoreError.recoveryCapacity }
            var row = SavedDictation(id: id, createdAt: now(), config: config)
            if let storageFailure {
                row.storageWarning = (storageFailure as? SessionStoreError ?? .unavailable).localizedDescription
            } else if retention != .off {
                do {
                    try reserve(4096)
                    try makeDirectory(folder(id))
                    try writeEncrypted(try JSONEncoder().encode(row), to: file(id, "header.bin"))
                    try writeState(row)
                    row.isDurable = true
                } catch {
                    diskUsage = nil
                    row.storageWarning = SessionStoreError.unavailable.localizedDescription
                }
            }
            rows[id] = row; active.insert(id); recordingReservations[id] = required
            return row
        }
    }

    func appendPCM(_ data: Data, to id: UUID,
                   onFailure: @escaping @Sendable (String) -> Void = { _ in }) {
        guard !data.isEmpty else { return }
        let admitted = admission.withLock {
            guard !droppedAudio.contains(id), data.count <= 256 * 1024, pendingBytes + data.count <= 2 * 1024 * 1024 else {
                droppedAudio.insert(id); return false
            }
            pendingBytes += data.count; return true
        }
        guard admitted else { onFailure(SessionStoreError.unavailable.localizedDescription); return }
        queue.async { [self] in
            defer { admission.withLock { pendingBytes -= data.count } }
            guard let row = rows[id], active.contains(id), row.status == .recording else { return }
            guard !admission.withLock({ droppedAudio.contains(id) }) else { flagStorageFailure(id); return }
            guard row.storageWarning == nil else { return }
            if retention == .off { return } // full in-memory audio is supplied at stop
            buffers[id, default: Data()].append(data)
            do {
                if buffers[id, default: Data()].count >= 32000 { try flushPCM(id) }
                if !flushScheduled {
                    flushScheduled = true
                    queue.asyncAfter(deadline: .now() + 1) { [self] in
                        flushScheduled = false
                        for session in Array(buffers.keys) {
                            do { try flushPCM(session) }
                            catch { flagStorageFailure(session); onFailure(SessionStoreError.unavailable.localizedDescription) }
                        }
                    }
                }
            } catch {
                flagStorageFailure(id)
                onFailure((error as? SessionStoreError ?? .unavailable).localizedDescription)
            }
        }
    }

    func finishAudio(_ id: UUID, recording: AudioRecorder.Recording, lease: SessionLease? = nil) async throws -> SavedDictation {
        try await perform { [self] in try lease?.check(); return try finishAudioSync(id, recording: recording) }
    }

    private func finishAudioSync(_ id: UUID, recording: AudioRecorder.Recording) throws -> SavedDictation {
        guard var row = rows[id], active.contains(id) else { throw SessionStoreError.missing }
        guard recording.samples.count <= maxAudioBytes / 2 else { throw SessionStoreError.audioLimit }
        let pcm = Self.pcm(recording.samples)
        if retention == .off || !row.isDurable || row.storageWarning != nil {
            try retainVolatile(pcm, id: id)
            row.isDurable = false
        } else {
            do {
                try flushPCM(id)
                let current = try readJournal(id)
                if current.data.count != pcm.count || current.partial {
                    try writeRawAtomic(try journalData(pcm), to: file(id, "audio.bin"))
                }
            } catch {
                diskUsage = nil
                try retainVolatile(pcm, id: id)
                row.isDurable = false; row.storageWarning = SessionStoreError.unavailable.localizedDescription
            }
        }
        buffers[id] = nil
        admission.withLock { _ = droppedAudio.remove(id) }
        row.audioBytes = pcm.count; row.isPartial = false; row.updatedAt = now(); row.status = .recorded
        rows[id] = row
        recordingReservations[id] = nil
        return persistOrFallback(id)
    }

    func markRecognizing(_ id: UUID, lease: SessionLease? = nil) async throws -> SavedDictation {
        try await perform { [self] in
            try lease?.check()
            try loadKeepingRAM(); try expire()
            guard var row = rows[id] else { throw SessionStoreError.missing }
            guard !active.contains(id) || row.status == .recording || row.status == .recorded else { throw SessionStoreError.busy }
            active.insert(id); row.status = .recognizing; row.attempts += 1; row.failureCode = nil
            row.updatedAt = now(); rows[id] = row
            return persistOrFallback(id)
        }
    }

    func saveTranscript(_ id: UUID, raw: String, text: String, keepAudio: Bool = false, needsReview: Bool = false, lease: SessionLease? = nil) async throws -> SavedDictation {
        try await perform { [self] in
            try lease?.check()
            guard var row = rows[id], active.contains(id) else { throw SessionStoreError.missing }
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SpeechRecognitionFailure.empty }
            guard raw.utf8.count + text.utf8.count <= 2 * 1024 * 1024 else { throw SessionStoreError.quota }
            row.rawText = raw; row.text = text; row.status = .ready; row.updatedAt = now(); row.failureCode = needsReview ? "speech-review" : nil
            row.insertionCode = nil; row.insertionReason = nil; row.typingProgress = nil
            rows[id] = row
            let saved = persistOrFallback(id)
            if retention == .off, !keepAudio, !needsReview { volatileAudio[id] = nil; rows[id]?.audioBytes = 0 }
            return saved
        }
    }

    func markFailed(_ id: UUID, code: String, cancelled: Bool = false) async {
        _ = try? await perform { [self] in
            guard var row = rows[id] else { return }
            row.status = cancelled ? .cancelled : .failed
            // Callers supply a closed category, never a raw server body/key.
            row.failureCode = String(code.prefix(40)); row.updatedAt = now(); rows[id] = row
            _ = persistOrFallback(id); active.remove(id); recordingReservations[id] = nil
        }
    }

    func recordInsertion(_ id: UUID, outcome: InsertionOutcome, lease: SessionLease? = nil) async throws {
        try await perform { [self] in
            try lease?.check()
            guard var row = rows[id], active.contains(id) else { throw SessionStoreError.missing }
            row.insertionCode = outcome.code; row.insertionReason = outcome.reason
            row.typingProgress = outcome.typingProgress
            row.status = outcome == .inserted || outcome == .attemptedUnverified ? .insertionRequested : .ready
            row.updatedAt = now(); rows[id] = row; _ = persistOrFallback(id)
        }
    }

    func setTargetApp(_ id: UUID, app: TargetApp) async {
        _ = try? await perform { [self] in
            guard rows[id] != nil else { return }
            rows[id]?.targetApp = app; _ = persistOrFallback(id)
        }
    }

    /// A later paste of saved text. A success replaces an earlier refusal; a
    /// failed repeat never hides that the text was once inserted.
    func recordRepeatPaste(_ id: UUID, outcome: InsertionOutcome) async {
        _ = try? await perform { [self] in
            guard var row = rows[id], !active.contains(id) else { return }
            row.repeatPastes += 1
            if !outcome.isFailure {
                row.insertionCode = outcome.code; row.insertionReason = nil; row.typingProgress = nil
                if row.status == .ready { row.status = .insertionRequested }
            }
            row.updatedAt = now(); rows[id] = row; _ = persistOrFallback(id)
        }
    }

    func release(_ id: UUID, insertionRequested: Bool = false, lease: SessionLease? = nil) async {
        _ = try? await perform { [self] in
            try lease?.check()
            if insertionRequested, rows[id] != nil {
                rows[id]?.status = .insertionRequested
                _ = persistOrFallback(id)
            }
            active.remove(id); recordingReservations[id] = nil
        }
    }

    func list() async throws -> [SavedDictation] {
        try await perform { [self] in
            try loadKeepingRAM(); try expire()
            return rows.values.sorted { $0.createdAt > $1.createdAt }
        }
    }

    func warnings() async -> [String] { (try? await perform { [self] in loadWarnings }) ?? [] }

    func audio(_ id: UUID) async throws -> AudioRecorder.Recording {
        try await perform { [self] in
            try loadKeepingRAM(); try expire()
            guard let row = rows[id], !row.config.endpointWasRedacted else { throw SessionStoreError.unsafeEndpoint }
            let pcm: Data
            if let memory = volatileAudio[id] { pcm = memory }
            else { pcm = try readJournal(id).data }
            guard !pcm.isEmpty else { throw SessionStoreError.missing }
            return Self.recording(pcm)
        }
    }

    func delete(_ id: UUID) async throws {
        try await perform { [self] in
            guard !active.contains(id) else { throw SessionStoreError.busy }
            try removeSession(id)
        }
    }

    func discardRecording(_ id: UUID) {
        queue.async { [self] in
            active.remove(id); recordingReservations[id] = nil
            do { try removeSession(id) }
            catch {
                rows[id]?.status = .cancelled
                rows[id]?.storageWarning = SessionStoreError.deletionFailed.localizedDescription
                buffers[id] = nil
            }
        }
    }

    func endFailure(_ id: UUID, recording: AudioRecorder.Recording? = nil, code: String, cancelled: Bool = false, interrupted: Bool = false,
                    insertionOutcome: InsertionOutcome? = nil) {
        queue.async { [self] in
            if let recording { _ = try? finishAudioSync(id, recording: recording) }
            guard var row = rows[id] else { return }
            row.status = interrupted ? .interrupted : (cancelled && row.text != nil ? .ready : (cancelled ? .cancelled : .failed))
            if interrupted { row.isPartial = true }
            if let outcome = insertionOutcome {
                row.insertionCode = outcome.code; row.insertionReason = outcome.reason; row.typingProgress = outcome.typingProgress
            }
            row.failureCode = code; row.updatedAt = now(); rows[id] = row
            _ = persistOrFallback(id); active.remove(id); recordingReservations[id] = nil
        }
    }

    func changeRetention(_ value: DictationRetention) async throws {
        try await perform { [self] in
            guard active.isEmpty else { throw SessionStoreError.busy }
            if value == .off {
                // Explicit user action: remove opaque encrypted files even if a
                // lost key prevents reading them. Startup in Off never does this.
                for dir in try sessionDirectories() {
                    if let id = UUID(uuidString: dir.lastPathComponent) { try removeSession(id) }
                }
                rows.removeAll(); volatileAudio.removeAll(); buffers.removeAll(); recordingReservations.removeAll()
                diskUsage = nil
                retention = value; loaded = true; return
            }
            let previous = retention
            retention = value
            do { loaded = false; try load(); try expire(strict: true) }
            catch { retention = previous; throw error }
        }
    }

    func preserveOnExit(_ id: UUID, recording: AudioRecorder.Recording?, insertionOutcome: InsertionOutcome? = nil) {
        queue.async { [self] in
            if let recording { _ = try? finishAudioSync(id, recording: recording) }
            guard var row = rows[id] else { return }
            if row.status == .recording { row.isPartial = true }
            if row.status == .recording || row.status == .recorded || row.status == .recognizing { row.status = .interrupted }
            if let outcome = insertionOutcome {
                row.insertionCode = outcome.code; row.insertionReason = outcome.reason; row.typingProgress = outcome.typingProgress
                row.status = .ready
            }
            rows[id] = row; _ = persistOrFallback(id); active.remove(id); recordingReservations[id] = nil
        }
    }

    func flush() async { await withCheckedContinuation { c in flush { c.resume() } } }
    func flush(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            for id in Array(buffers.keys) { do { try flushPCM(id) } catch { flagStorageFailure(id) } }
            completion()
        }
    }

    // MARK: Queue-only persistence

    private func loadKeepingRAM() throws {
        do { try load() }
        catch {
            guard !rows.isEmpty else { throw error }
            loadWarnings = [(error as? SessionStoreError ?? .unavailable).localizedDescription]
        }
    }

    private func load() throws {
        guard !loaded else { return }
        diskUsage = nil
        if retention == .off { loaded = true; return }
        try makeDirectory(directory)
        // A rename commits deletion before recursive removal. A crash during
        // removal cannot make a partially deleted dictation visible again.
        for path in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where path.lastPathComponent.hasPrefix(".deleted-") {
            try FileManager.default.removeItem(at: path)
        }
        let dirs = try sessionDirectories()
        key = try keyProvider.key(createIfMissing: dirs.isEmpty)
        // A failed scan should not make existing recordings unreadable. A new
        // write must first obtain a complete inventory or fall back to RAM.
        diskUsage = try? scanDiskUsage()
        var restored: [UUID: SavedDictation] = [:]
        for dir in dirs {
            guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            do {
                var row = try readState(id)
                let migration = row.schemaVersion == 1
                guard row.id == id else { throw SessionStoreError.unavailable }
                let journal: (data: Data, partial: Bool)
                do { journal = try readJournal(id) }
                catch {
                    journal = (Data(), true)
                    loadWarnings.append(String(localized: "Some saved audio could not be opened. Available text has been preserved."))
                }
                row.audioBytes = journal.data.count
                if row.status == .recording { row.isPartial = true }
                if row.status == .recording || row.status == .recorded || row.status == .recognizing { row.status = .interrupted }
                row.isPartial = row.isPartial || journal.partial
                row.schemaVersion = 2; row.isDurable = true
                restored[id] = row
                if migration { try writeState(row) }
                // Recording/recognizing is never resumed or reinserted on launch.
            } catch {
                loadWarnings.append((error as? SessionStoreError ?? .unavailable).localizedDescription)
            }
        }
        // Preserve RAM-only fallback when a retention control refreshes disk data.
        for (id, row) in rows where !row.isDurable { restored[id] = row }
        rows = restored; loaded = true
        try expire()
    }

    private func readState(_ id: UUID) throws -> SavedDictation {
        for name in ["state.bin", "previous.bin", "header.bin"] {
            do {
                let decoded = try JSONDecoder().decode(SavedDictation.self, from: readEncrypted(file(id, name)))
                return decoded
            } catch SessionStoreError.futureSchema { throw SessionStoreError.futureSchema }
            catch { continue }
        }
        throw SessionStoreError.unavailable
    }

    private func persistOrFallback(_ id: UUID) -> SavedDictation {
        guard var row = rows[id] else { preconditionFailure("Unknown session") }
        if retention != .off, row.storageWarning == nil {
            do { try writeState(row); row.isDurable = true }
            catch {
                diskUsage = nil
                row.isDurable = false
                row.storageWarning = SessionStoreError.unavailable.localizedDescription
            }
        }
        rows[id] = row
        return row
    }

    private func writeState(_ row: SavedDictation) throws {
        let state = file(row.id, "state.bin")
        if FileManager.default.fileExists(atPath: state.path) {
            let bytes = try readRaw(state)
            // Never overwrite the last valid fallback with a corrupt manifest.
            if (try? JSONDecoder().decode(SavedDictation.self, from: decrypt(bytes))) != nil {
                try writeRawAtomic(bytes, to: file(row.id, "previous.bin"))
            }
        }
        try writeEncrypted(JSONEncoder().encode(row), to: state)
    }

    private func flushPCM(_ id: UUID) throws {
        guard let bytes = buffers[id], !bytes.isEmpty, let row = rows[id], row.storageWarning == nil else { return }
        guard row.audioBytes + bytes.count <= maxAudioBytes else { throw SessionStoreError.audioLimit }
        let frame = try journalData(bytes)
        try reserve(frame.count)
        let url = file(id, "audio.bin")
        var committed = false
        defer { if !committed { diskUsage = nil } }
        try fault(.append, url)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let offset = try handle.seekToEnd()
        guard offset <= UInt64(maxAudioBytes + 1024 * 1024) else { throw SessionStoreError.audioLimit }
        try handle.write(contentsOf: frame); try handle.synchronize()
        syncDirectory(folder(id))
        try fault(.afterAppend, url)
        diskUsage?.setSize(Int(offset) + frame.count, for: url)
        committed = true
        rows[id]?.audioBytes += bytes.count; buffers[id] = nil
    }

    private func journalData(_ pcm: Data) throws -> Data {
        var result = Data()
        for offset in stride(from: 0, to: pcm.count, by: 32000) {
            let chunk = pcm.subdata(in: offset..<min(offset + 32000, pcm.count))
            let sealed = try encrypt(chunk)
            var size = UInt32(sealed.count).littleEndian
            withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
            result.append(sealed)
        }
        return result
    }

    private func readJournal(_ id: UUID) throws -> (data: Data, partial: Bool) {
        let url = file(id, "audio.bin")
        guard FileManager.default.fileExists(atPath: url.path) else { return (Data(), false) }
        let source = try readRaw(url)
        guard source.count <= maxAudioBytes + 1024 * 1024 else { throw SessionStoreError.audioLimit }
        var output = Data(), cursor = 0
        while cursor + 4 <= source.count {
            let size = source[cursor..<(cursor + 4)].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
            let end = cursor + 4 + Int(size)
            guard size >= 28, size <= 32000 + 28, end <= source.count else { break }
            do {
                let plain = try decrypt(source.subdata(in: (cursor + 4)..<end))
                guard plain.count.isMultiple(of: 2) else { break }
                output.append(plain); cursor = end
            } catch { break }
        }
        return (output, cursor != source.count)
    }

    private func expire(strict: Bool = false) throws {
        guard retention != .off else { return }
        for (id, row) in Array(rows) where !active.contains(id) {
            do {
            let age = now().timeIntervalSince(row.createdAt)
            if age >= retention.textLifetime { try removeSession(id) }
            else if age >= 86400, row.audioBytes > 0 {
                let audio = file(id, "audio.bin")
                if FileManager.default.fileExists(atPath: audio.path) { try fault(.remove, audio); try FileManager.default.removeItem(at: audio) }
                diskUsage?.setSize(0, for: audio)
                volatileAudio[id] = nil; rows[id]?.audioBytes = 0
                _ = persistOrFallback(id)
            }
            } catch {
                diskUsage = nil
                if strict { throw error }
                let warning = String(localized: "Some expired dictations could not be deleted. Check disk access and try again.")
                if !loadWarnings.contains(warning) { loadWarnings.append(warning) }
            }
        }
    }

    private func removeSession(_ id: UUID) throws {
        let path = folder(id)
        var committed = false
        defer { if !committed { diskUsage = nil } }
        if FileManager.default.fileExists(atPath: path.path) {
            try fault(.remove, path)
            let tombstone = directory.appendingPathComponent(".deleted-\(id.uuidString)")
            try FileManager.default.moveItem(at: path, to: tombstone)
            syncDirectory(directory)
            // If physical removal fails, the committed tombstone stays hidden
            // and cleanup retries on next launch; report the failure to caller.
            rows[id] = nil; volatileAudio[id] = nil; buffers[id] = nil; active.remove(id); recordingReservations[id] = nil
            try FileManager.default.removeItem(at: tombstone)
        }
        diskUsage?.removeDirectory(path)
        committed = true
        rows[id] = nil; volatileAudio[id] = nil; buffers[id] = nil; active.remove(id); recordingReservations[id] = nil
        admission.withLock { _ = droppedAudio.remove(id) }
    }

    private func evictOldestInMemory(keeping limit: Int) {
        let finished = rows.values.filter { !active.contains($0.id) }.sorted { $0.createdAt < $1.createdAt }
        var excess = rows.count - limit
        for row in finished where excess > 0 {
            rows[row.id] = nil; volatileAudio[row.id] = nil; buffers[row.id] = nil
            excess -= 1
        }
    }

    private func retainVolatile(_ data: Data, id: UUID) throws {
        let used = volatileAudio.filter { $0.key != id }.values.reduce(0) { $0 + $1.count }
        guard used + data.count + reservedBytes(excluding: id) <= maxVolatileBytes else { throw SessionStoreError.quota }
        volatileAudio[id] = data
    }

    private func reservedBytes(excluding id: UUID? = nil) -> Int {
        recordingReservations.reduce(0) { total, entry in
            total + (entry.key == id ? 0 : max(0, entry.value - (volatileAudio[entry.key]?.count ?? 0)))
        }
    }

    private func flagStorageFailure(_ id: UUID) {
        rows[id]?.isDurable = false
        rows[id]?.storageWarning = SessionStoreError.unavailable.localizedDescription
        buffers[id] = nil
    }

    private func sessionDirectories() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])
            .filter { UUID(uuidString: $0.lastPathComponent) != nil && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }
    }
    private func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func file(_ id: UUID, _ name: String) -> URL { folder(id).appendingPathComponent(name) }

    private func makeDirectory(_ path: URL) throws {
        if FileManager.default.fileExists(atPath: path.path), try path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { throw SessionStoreError.unavailable }
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var path = path; try path.setResourceValues(values)
    }
    /// Track logical file bytes, the same units used by the on-disk quota.
    /// File sizes include the encrypted journal, current and previous manifests,
    /// and any other regular files found during reconciliation.
    private struct DiskUsage {
        private(set) var total = 0
        private var files: [String: [String: Int]] = [:]

        // Enumerated URLs may resolve /var to /private/var. Key by path
        // relative to the store, grouping nested files under their session.
        // The store itself only writes direct children of a session directory.
        mutating func setSize(_ size: Int, for file: URL, depth: Int = 2) {
            let relative = file.pathComponents.suffix(depth)
            let directory = relative.first ?? ""
            let name = relative.dropFirst().joined(separator: "/")
            let old = files[directory, default: [:]].updateValue(size, forKey: name)
            total += size - (old ?? 0)
        }

        mutating func removeDirectory(_ directory: URL) {
            if let removed = files.removeValue(forKey: directory.lastPathComponent) {
                total -= removed.values.reduce(0, +)
            }
        }
    }

    private var quotaScans = (count: 0, time: Duration.zero)

    func quotaScanMetrics() async throws -> (count: Int, time: Duration, used: Int?) {
        try await perform { (self.quotaScans.count, self.quotaScans.time, self.diskUsage?.total) }
    }

    private func scanDiskUsage() throws -> DiskUsage {
        let start = ContinuousClock.now
        defer { quotaScans.count += 1; quotaScans.time += start.duration(to: .now) }
        var usage = DiskUsage()
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        var scanError: Error?
        guard let iterator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in scanError = error; return false }
        ) else { throw SessionStoreError.unavailable }
        for case let file as URL in iterator {
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else { continue }
            guard let size = values.fileSize, size >= 0, size <= Int.max - usage.total else {
                throw SessionStoreError.unavailable
            }
            usage.setSize(size, for: file, depth: iterator.level)
        }
        if let scanError { throw scanError }
        return usage
    }

    private func reserve(_ bytes: Int) throws {
        if diskUsage == nil { diskUsage = try scanDiskUsage() }
        // Atomic replacement still needs space for the entire temporary copy.
        guard let used = diskUsage?.total, bytes <= maxBytes, used <= maxBytes - bytes else {
            diskUsage = nil
            throw SessionStoreError.quota
        }
    }
    private func readRaw(_ url: URL) throws -> Data {
        try fault(.read, url)
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
        let limit = url.lastPathComponent == "audio.bin" ? maxAudioBytes + 1024 * 1024 : 3 * 1024 * 1024
        guard values.isSymbolicLink != true, values.isRegularFile == true,
              (values.fileSize ?? Int.max) <= limit else { throw SessionStoreError.unavailable }
        return try Data(contentsOf: url)
    }
    private func encrypt(_ data: Data) throws -> Data {
        guard let key, let bytes = try AES.GCM.seal(data, using: key).combined else { throw SessionStoreError.keyUnavailable }
        return bytes
    }
    private func decrypt(_ data: Data) throws -> Data {
        guard let key else { throw SessionStoreError.keyUnavailable }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
    }
    private func readEncrypted(_ path: URL) throws -> Data { try decrypt(readRaw(path)) }
    private func writeEncrypted(_ data: Data, to url: URL) throws { try writeRawAtomic(encrypt(data), to: url) }
    private func writeRawAtomic(_ data: Data, to url: URL) throws {
        let limit = url.lastPathComponent == "audio.bin" ? maxAudioBytes + 1024 * 1024 : 3 * 1024 * 1024
        guard data.count <= limit else { throw SessionStoreError.quota }
        try reserve(data.count)
        var committed = false
        defer { if !committed { diskUsage = nil } }
        try fault(.atomicWrite, url)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url); defer { try? handle.close() }
        try handle.synchronize()
        let fd = Darwin.open(url.deletingLastPathComponent().path, O_RDONLY)
        guard fd >= 0 else { throw SessionStoreError.unavailable }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw SessionStoreError.unavailable }
        try fault(.afterAtomicWrite, url)
        diskUsage?.setSize(data.count, for: url)
        committed = true
    }
    private func syncDirectory(_ url: URL) {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return }
        _ = fsync(fd); Darwin.close(fd)
    }
    static func pcm(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            var value = Int16(max(-1, min(1, sample.isFinite ? sample : 0)) * 32767).littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        return data
    }
    private static func recording(_ bytes: Data) -> AudioRecorder.Recording {
        var samples = [Float](); samples.reserveCapacity(bytes.count / 2)
        for i in stride(from: 0, to: bytes.count - 1, by: 2) {
            let value = UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
            samples.append(Float(Int16(bitPattern: value)) / 32768)
        }
        return .init(samples: samples, duration: Double(samples.count) / 16000)
    }
}
