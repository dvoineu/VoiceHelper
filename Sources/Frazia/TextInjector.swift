import AppKit
import Carbon

/// Validates the original target and returns an honest delivery outcome.
@MainActor
enum TextInjector {
    private static let restoration = ClipboardRestoration()
    @discardableResult static func restorePendingClipboard() -> Bool { restoration.restorePending() }
    static func leavePendingClipboardOnQuit() { restoration.discard() }
    static var hasPendingClipboard: Bool { restoration.hasPending }
    static var clipboardRestorationFailed: Bool { restoration.lastRestoreFailed }
    /// Apps whose pastes have been confirmed often enough to restore the
    /// clipboard on a timer after an unconfirmed paste.
    static let pasteTrust = PasteTrustLedger(defaults: .standard)
    static func captureTarget() async -> InsertionDestination { await InsertionClient.system.capture() }

    /// Keep a stalled AX request off the critical path. A structured task group
    /// would still wait for an uncooperative IPC call when leaving its scope.
    static func boundedTarget(timeout: Duration, capture: @escaping @MainActor () async -> InsertionDestination) async -> InsertionDestination {
        let (results, continuation) = AsyncStream<InsertionDestination>.makeStream()
        let lookup = Task {
            guard !Task.isCancelled else { return }
            continuation.yield(await capture())
            continuation.finish()
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer { lookup.cancel(); deadline.cancel() }
        var iterator = results.makeAsyncIterator()
        return await iterator.next() ?? .manual(.unknownTarget)
    }

    enum Method: String, CaseIterable, Identifiable {
        case accessibility
        case paste
        case type
        var id: String { rawValue }
        var label: String {
            switch self {
            case .accessibility: return String(localized: "Accessibility")
            case .paste: return String(localized: "Paste via clipboard (⌘V)")
            case .type: return String(localized: "Type characters")
            }
        }
        var caption: String {
            switch self {
            case .paste:
                return String(localized: "Fastest. Works in most apps.")
            case .type:
                return String(localized: "Types letter by letter. For terminals, VNC, and virtual machines.")
            case .accessibility:
                return String(localized: "Writes directly into the field without touching the clipboard. Not supported in all apps.")
            }
        }
    }

    @discardableResult
    static func insert(_ text: String, method: Method, restoreClipboard: Bool,
                       target: InsertionDestination? = nil, verify: Bool = false,
                       verificationLease: SessionLease? = nil,
                       client: InsertionClient? = nil, pasteboard: NSPasteboard = .general,
                       clipboard: ClipboardRestoration? = nil,
                       executionLease: SessionLease? = nil,
                       relaxedTarget: Bool = false,
                       trust: PasteTrustLedger? = nil,
                       trustedRestoreDelay: TimeInterval = PasteTrust.restoreDelay,
                       onTypingProgress: ((TypingProgress) -> Void)? = nil) async throws -> InsertionOutcome {
        func checkExecution() throws { try Task.checkCancellation(); try executionLease?.check() }
        try checkExecution()
        let client = client ?? .system
        let destination: InsertionDestination
        if let target { destination = target } else { destination = await client.capture() }
        guard case .target(let original) = destination else {
            if case .manual(let reason) = destination { return .requiresManualCopy(reason) }
            return .requiresManualCopy(.unknownTarget)
        }
        if original.secure { return .requiresManualCopy(.secureField) }
        if !original.editable { return .requiresManualCopy(.notEditable) }
        let total = text.utf16.count
        guard let range = original.selection, range.location >= 0, range.length >= 0,
              range.location != NSNotFound, range.length != NSNotFound,
              range.length <= Int.max - range.location, total <= Int.max - range.location else {
            return .requiresManualCopy(.unknownTarget)
        }
        var expectedSelection = original.selection
        var pendingCaret: NSRange?
        func refusal() async throws -> InsertionReason? {
            for attempt in 0..<20 {
            try checkExecution()
            let current = await (client.recapture ?? client.capture)()
            try checkExecution()
            if case .manual(let reason) = current { return reason }
            // Fast reliability: the same app in front with an editable,
            // non-secure focused field is enough.
            if relaxedTarget, case .target(let next) = current, next.pid == original.pid, !next.secure, next.editable {
                pendingCaret = nil; return nil
            }
            guard case .target(let next) = current, original.sameField(next) else { return .focusChanged }
            if next.secure { return .secureField }
            if !next.editable { return .notEditable }
            // Terminal-like fields: the AX selection follows program output.
            if !original.caretTracked { pendingCaret = nil; return nil }
            if next.selection == expectedSelection { pendingCaret = nil; return nil }
            if pendingCaret != nil, next.selection == pendingCaret, attempt < 19 {
                try await Task.sleep(nanoseconds: 10_000_000); continue
            }
            return .focusChanged
            }
            return .focusChanged
        }
        if let reason = try await refusal() { return .requiresManualCopy(reason) }
        let owner = clipboard ?? restoration
        let consent = verificationLease ?? SessionLease()
        var pasteRequested = false
        if method == .accessibility {
            guard original.axWritable else { return .requiresManualCopy(.notEditable) }
            // A failed/uncertain AX request is never followed by a second write.
            let lease = SessionLease()
            let result = await withTaskCancellationHandler { await client.replace(original, text, lease) } onCancel: { lease.cancel() }
            try checkExecution()
            switch result {
            case .accepted: break
            case .refused(let reason): return .requiresManualCopy(reason)
            case .uncertain: return .attemptedUnverified
            }
        } else if method == .type {
            var sent = 0
            func stopped(_ reason: InsertionReason) -> InsertionOutcome {
                .typingInterrupted(.init(sentUTF16: sent, totalUTF16: total), reason)
            }
            do {
                try await typeOut(text, beforeChunk: {
                    if let reason = try await refusal() { throw TypingStop.refused(reason) }
                }, wait: client.waitForNextKeystroke) { units in
                    try checkExecution()
                    try client.postUnicode(units, original.pid)
                    sent += units.count
                    onTypingProgress?(.init(sentUTF16: sent, totalUTF16: total))
                    if let range = expectedSelection {
                        pendingCaret = range
                        expectedSelection = NSRange(location: range.location + units.count, length: 0)
                    }
                }
            } catch is CancellationError {
                if sent > 0 { return stopped(.cancelled) }
                throw CancellationError()
            } catch TypingStop.refused(let reason) {
                return sent > 0 ? stopped(reason) : .requiresManualCopy(reason)
            } catch { return sent > 0 ? stopped(.eventCreation) : .failed(.eventCreation) }
        } else {
            // An earlier unconfirmed paste still owns the clipboard: chain onto it
            // and keep the user's original clipboard for the eventual restore,
            // instead of refusing every dictation after an unverified paste.
            let chained = owner.pendingOriginal(on: pasteboard)
            guard chained != nil || !owner.hasPending else { return .requiresManualCopy(.previousPastePending) }
            let post: () -> Void
            do { post = try client.preparePaste(original.pid) } catch { return .failed(.eventCreation) }
            let snapshot: PasteboardSnapshot
            do { snapshot = try await PasteboardSnapshot.capture(pasteboard: pasteboard) } catch { return .failed(.clipboardRead) }
            if let reason = try await refusal() { return .requiresManualCopy(reason) }
            let replacement: ClipboardReplacement
            do { replacement = try client.writeClipboard(text, pasteboard, snapshot) } catch { return .failed(.clipboardWrite) }
            owner.hold(chained ?? replacement.previous, pasteboard: pasteboard, changeCount: replacement.changeCount)
            guard replacement.isCurrent(on: pasteboard) else { owner.discard(); return .failed(.clipboardWrite) }
            pasteRequested = true
            post()
        }
        if verify, original.caretTracked {
            // Poll only the expected inserted range; no additional write/retry.
            for _ in 0..<10 {
                try Task.checkCancellation()
                guard (try? consent.check()) != nil else { return .attemptedUnverified }
                let verified: Bool
                if text.utf16.count <= 32768 {
                    verified = await withTaskCancellationHandler { await client.verify(original, text, consent) } onCancel: { consent.cancel() }
                } else { verified = false }
                try Task.checkCancellation()
                if verified {
                    if pasteRequested {
                        trust?.record(original.bundleID, confirmed: true)
                        if restoreClipboard {
                            owner.restorePending()
                            log("clipboard restored: confirmed paste")
                        } else { owner.discard() }
                    }
                    return .inserted
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            if pasteRequested { trust?.record(original.bundleID, confirmed: false) }
        }
        // An unconfirmed paste keeps the clipboard pending. Only apps with a
        // clean confirmed history get a timed restore; others wait for the next
        // paste, a user copy or quit.
        if pasteRequested, restoreClipboard, trust?.isTrusted(original.bundleID) == true {
            owner.scheduleRestore(after: trustedRestoreDelay)
        }
        return .attemptedUnverified
    }

    // MARK: - Keystrokes

    private enum TypingStop: Error { case refused(InsertionReason) }

    static func typeOut(_ text: String, beforeChunk: () async throws -> Void = {},
                        wait: () async throws -> Void = { try await Task.sleep(nanoseconds: 8_000_000) },
                        post: ([UniChar]) throws -> Void) async throws {
        var chunks = UnicodeChunks(text)
        var first = true
        while let chunk = chunks.next() {
            if !first { try await wait() }
            try Task.checkCancellation()
            try await beforeChunk()
            try Task.checkCancellation()
            try post(chunk)
            first = false
        }
    }

    /// Only one small chunk is owned; a boundary high surrogate is carried over.
    private struct UnicodeChunks: IteratorProtocol {
        private var units: String.UTF16View.Iterator
        private var carried: UniChar?
        init(_ text: String) { units = text.utf16.makeIterator() }
        mutating func next() -> [UniChar]? {
            var chunk: [UniChar] = []
            if let carried { chunk.append(carried); self.carried = nil }
            while chunk.count < 24, let unit = units.next() { chunk.append(unit) }
            if let last = chunk.last, (0xD800...0xDBFF).contains(last) {
                carried = chunk.removeLast()
            }
            return chunk.isEmpty ? nil : chunk
        }
    }

    enum InjectionError: LocalizedError {
        case eventCreation
        var errorDescription: String? { String(localized: "Could not create keyboard events. Start dictation again.") }
    }
}

/// Owns the bytes, rather than lazy NSPasteboardItems invalidated by clearContents.
@MainActor
struct PasteboardSnapshot {
    struct ReadError: LocalizedError {
        var errorDescription: String? { String(localized: "Could not read the clipboard. Copy its contents again and retry dictation.") }
    }
    let items: [[NSPasteboard.PasteboardType: Data]]
    let changeCount: Int
    let boardName: String

    init(pasteboard: NSPasteboard) throws {
        let start = pasteboard.changeCount
        changeCount = start; boardName = pasteboard.name.rawValue
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .alwaysDeny { throw ReadError() }
        guard start >= 0, let source = pasteboard.pasteboardItems else { throw ReadError() }
        items = try source.map { item in
            var representations: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { throw ReadError() }
                representations[type] = data
            }
            return representations
        }
        guard pasteboard.changeCount == start else { throw ReadError() }
    }

    /// NSPasteboard instances are cached by name. Keep all access on MainActor,
    /// including promised representations that may call AppKit data providers.
    static func capture(pasteboard: NSPasteboard) async throws -> Self {
        try Task.checkCancellation()
        return try Self(pasteboard: pasteboard)
    }

    @discardableResult
    @MainActor func restore(to pasteboard: NSPasteboard, ifUnchanged count: Int) -> Bool {
        if case .restored = restoreResult(to: pasteboard, ifUnchanged: count) { return true }
        return false
    }
    enum RestoreResult { case restored, superseded, failed(Int) }
    @MainActor func restoreResult(to pasteboard: NSPasteboard, ifUnchanged count: Int,
                       write: (([NSPasteboardItem], NSPasteboard) -> Bool)? = nil) -> RestoreResult {
        guard pasteboard.changeCount == count else { return .superseded }
        var restored: [NSPasteboardItem] = []
        for representations in items {
            let item = NSPasteboardItem()
            for (type, data) in representations {
                guard item.setData(data, forType: type) else { return .failed(count) }
            }
            restored.append(item)
        }
        guard pasteboard.changeCount == count else { return .superseded }
        let owned = pasteboard.clearContents()
        guard pasteboard.changeCount == owned else { return .superseded }
        let success = restored.isEmpty || (write?(restored, pasteboard) ?? pasteboard.writeObjects(restored))
        return success ? .restored : .failed(owned)
    }
}

/// Keeps the user's original clipboard across back-to-back insertions and quit.
@MainActor
final class ClipboardRestoration {
    private struct Pending {
        let id: UUID
        let snapshot: PasteboardSnapshot
        let pasteboard: NSPasteboard
        let changeCount: Int
    }
    private var pending: Pending?
    private(set) var lastRestoreFailed = false
    private let write: (([NSPasteboardItem], NSPasteboard) -> Bool)?
    init(write: (([NSPasteboardItem], NSPasteboard) -> Bool)? = nil) { self.write = write }
    private var timedRestore: Task<Void, Never>?
    var hasPending: Bool {
        if let pending, pending.pasteboard.changeCount != pending.changeCount {
            // Someone else wrote the clipboard (usually the user copying):
            // never overwrite it with the old contents.
            self.pending = nil
            log("clipboard pending dropped: the clipboard changed")
        }
        return pending != nil
    }

    /// Restores the held clipboard after `delay` if this paste still owns it.
    func scheduleRestore(after delay: TimeInterval) {
        guard let id = pending?.id else { return }
        timedRestore?.cancel()
        timedRestore = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard let self, !Task.isCancelled, self.pending?.id == id, self.hasPending else { return }
            if self.restorePending() { log("clipboard restored: trusted app after delay") }
        }
    }

    /// The clipboard from before an unconfirmed paste, while `pasteboard` still
    /// holds exactly what that paste wrote.
    func pendingOriginal(on pasteboard: NSPasteboard) -> PasteboardSnapshot? {
        guard hasPending, let pending, pending.pasteboard.name == pasteboard.name else { return nil }
        return pending.snapshot
    }

    func hold(_ snapshot: PasteboardSnapshot, pasteboard: NSPasteboard, changeCount: Int) {
        pending = Pending(id: UUID(), snapshot: snapshot, pasteboard: pasteboard, changeCount: changeCount)
    }

    func snapshotBeforeReplacing(pasteboard: NSPasteboard) throws -> PasteboardSnapshot {
        if let pending, pending.pasteboard.name == pasteboard.name,
           pending.changeCount == pasteboard.changeCount { return pending.snapshot }
        restorePending()
        return try PasteboardSnapshot(pasteboard: pasteboard)
    }

    @discardableResult
    func restorePending() -> Bool {
        guard let pending else { return true }
        switch pending.snapshot.restoreResult(to: pending.pasteboard, ifUnchanged: pending.changeCount, write: write) {
        case .restored, .superseded: self.pending = nil; lastRestoreFailed = false; return true
        case .failed(let owned):
            lastRestoreFailed = true
            self.pending = pending.pasteboard.changeCount == owned
                ? Pending(id: pending.id, snapshot: pending.snapshot, pasteboard: pending.pasteboard, changeCount: owned) : nil
            return false
        }
    }

    func discard() { pending = nil; lastRestoreFailed = false; timedRestore?.cancel() }
}

/// Copy is explicit, but a failed write must not erase the user's old formats.
@MainActor
struct ClipboardReplacement {
    let previous: PasteboardSnapshot
    let changeCount: Int
    let marker: String
    func isCurrent(on board: NSPasteboard) -> Bool {
        board.changeCount == changeCount && board.string(forType: ClipboardWriter.markerType) == marker && board.changeCount == changeCount
    }
}

@MainActor
enum ClipboardWriter {
    static let markerType = NSPasteboard.PasteboardType("dev.voicehelper.clipboard-operation")
    @discardableResult
    static func copy(_ text: String, to board: NSPasteboard, snapshot: PasteboardSnapshot? = nil,
                     write: (([NSPasteboardItem]) -> Bool)? = nil) throws -> ClipboardReplacement {
        let previous = try snapshot ?? PasteboardSnapshot(pasteboard: board)
        guard previous.boardName == board.name.rawValue, board.changeCount == previous.changeCount else { throw PasteboardSnapshot.ReadError() }
        let item = NSPasteboardItem()
        let marker = UUID().uuidString
        guard item.setString(text, forType: .string), item.setString(marker, forType: markerType) else { throw PasteboardSnapshot.ReadError() }
        let count = board.clearContents()
        guard board.changeCount == count else { throw PasteboardSnapshot.ReadError() }
        guard (write?([item]) ?? board.writeObjects([item])) else {
            _ = previous.restore(to: board, ifUnchanged: count)
            throw PasteboardSnapshot.ReadError()
        }
        let receipt = ClipboardReplacement(previous: previous, changeCount: board.changeCount, marker: marker)
        guard receipt.isCurrent(on: board) else { throw PasteboardSnapshot.ReadError() }
        return receipt
    }
}

/// Per-app paste history, by bundle ID only: an app is trusted after three
/// confirmed pastes and no unconfirmed one.
struct PasteTrust: Codable, Equatable, Sendable {
    static let restoreDelay: TimeInterval = 1.5
    static let requiredConfirmations = 3
    struct Counts: Codable, Equatable, Sendable { var confirmed = 0; var unconfirmed = 0 }
    private(set) var apps: [String: Counts] = [:]

    mutating func record(_ bundleID: String?, confirmed: Bool) {
        guard let bundleID, !bundleID.isEmpty else { return }
        if confirmed { apps[bundleID, default: Counts()].confirmed += 1 }
        else { apps[bundleID, default: Counts()].unconfirmed += 1 }
    }

    func isTrusted(_ bundleID: String?) -> Bool {
        guard let bundleID, let counts = apps[bundleID] else { return false }
        return counts.confirmed >= Self.requiredConfirmations && counts.unconfirmed == 0
    }
}

@MainActor
final class PasteTrustLedger {
    private(set) var trust: PasteTrust
    private let defaults: UserDefaults?
    private static let key = "pasteTrust"

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        trust = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PasteTrust.self, from: $0) } ?? PasteTrust()
    }

    func record(_ bundleID: String?, confirmed: Bool) {
        trust.record(bundleID, confirmed: confirmed)
        if let data = try? JSONEncoder().encode(trust) { defaults?.set(data, forKey: Self.key) }
    }

    func isTrusted(_ bundleID: String?) -> Bool { trust.isTrusted(bundleID) }
}
