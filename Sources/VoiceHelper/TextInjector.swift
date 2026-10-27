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
    static func captureTarget() async -> InsertionDestination { await InsertionClient.system.capture() }

    enum Method: String, CaseIterable, Identifiable {
        case accessibility
        case paste
        case type
        var id: String { rawValue }
        var label: String {
            switch self {
            case .accessibility: return String(localized: "Insert using Accessibility")
            case .paste: return String(localized: "Paste at cursor (⌘V)")
            case .type: return String(localized: "Type as keystrokes")
            }
        }
    }

    @discardableResult
    static func insert(_ text: String, method: Method, restoreClipboard: Bool,
                       target: InsertionDestination? = nil, verify: Bool = false,
                       verificationLease: SessionLease? = nil,
                       client: InsertionClient? = nil, pasteboard: NSPasteboard = .general,
                       clipboard: ClipboardRestoration? = nil) async throws -> InsertionOutcome {
        try Task.checkCancellation()
        let client = client ?? .system
        let destination: InsertionDestination
        if let target { destination = target } else { destination = await client.capture() }
        guard case .target(let original) = destination else {
            if case .manual(let reason) = destination { return .requiresManualCopy(reason) }
            return .requiresManualCopy(.unknownTarget)
        }
        if original.secure { return .requiresManualCopy(.secureField) }
        if !original.editable { return .requiresManualCopy(.notEditable) }
        guard let range = original.selection, range.location >= 0, range.length >= 0,
              range.location != NSNotFound, range.length != NSNotFound,
              range.length <= Int.max - range.location, text.utf16.count <= Int.max - range.location else {
            return .requiresManualCopy(.unknownTarget)
        }
        var expectedSelection = original.selection
        var pendingCaret: NSRange?
        func refusal() async throws -> InsertionReason? {
            for attempt in 0..<20 {
            try Task.checkCancellation()
            let current = await client.capture()
            try Task.checkCancellation()
            if case .manual(let reason) = current { return reason }
            guard case .target(let next) = current, original.sameField(next) else { return .focusChanged }
            if next.secure { return .secureField }
            if !next.editable { return .notEditable }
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
            _ = await withTaskCancellationHandler { await client.replace(original, text, lease) } onCancel: { lease.cancel() }
            try Task.checkCancellation()
        } else if method == .type {
            var sent = false
            do {
                for units in unicodeChunks(text) {
                    if let reason = try await refusal() { return sent ? .attemptedUnverified : .requiresManualCopy(reason) }
                    try client.postUnicode(units, original.pid)
                    sent = true
                    if let range = expectedSelection {
                        pendingCaret = range
                        expectedSelection = NSRange(location: range.location + units.count, length: 0)
                    }
                    // The caret moves after our own chunk. Revalidate field
                    // identity separately below; never compare to its old caret.
                    if text.utf16.count > units.count { try await Task.sleep(nanoseconds: 8_000_000) }
                }
            } catch is CancellationError { throw CancellationError() }
            catch { return sent ? .attemptedUnverified : .failed(.eventCreation) }
        } else {
            guard !owner.hasPending else { return .requiresManualCopy(.previousPastePending) }
            let post: () -> Void
            do { post = try client.preparePaste(original.pid) } catch { return .failed(.eventCreation) }
            let snapshot: PasteboardSnapshot
            do { snapshot = try await PasteboardSnapshot.capture(pasteboard: pasteboard) } catch { return .failed(.clipboardRead) }
            if let reason = try await refusal() { return .requiresManualCopy(reason) }
            let replacement: ClipboardReplacement
            do { replacement = try client.writeClipboard(text, pasteboard, snapshot) } catch { return .failed(.clipboardWrite) }
            owner.hold(replacement.previous, pasteboard: pasteboard, changeCount: replacement.changeCount)
            guard replacement.isCurrent(on: pasteboard) else { owner.discard(); return .failed(.clipboardWrite) }
            pasteRequested = true
            post()
        }
        if verify {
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
                        if restoreClipboard { owner.restorePending() } else { owner.discard() }
                    }
                    return .inserted
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        return .attemptedUnverified
    }

    // MARK: - Keystrokes

    static func typeOut(_ text: String, post: ([UniChar]) throws -> Void) async throws {
        let chunks = unicodeChunks(text)
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            try post(chunk)
            if index + 1 < chunks.count { try await Task.sleep(nanoseconds: 8_000_000) }
        }
    }

    private static func unicodeChunks(_ text: String) -> [[UniChar]] {
        let units = Array(text.utf16)
        var index = 0, chunks: [[UniChar]] = []
        while index < units.count {
            var length = min(24, units.count - index)
            // Never split a surrogate pair across two events.
            if length < units.count - index {
                let last = units[index + length - 1]
                if (0xD800...0xDBFF).contains(last) { length -= 1 }
            }
            guard length > 0 else { break }

            chunks.append(Array(units[index..<(index + length)]))
            index += length
        }
        return chunks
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
        var errorDescription: String? { "Could not read the clipboard. Copy its contents again and retry dictation." }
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
    var hasPending: Bool {
        if let pending, pending.pasteboard.changeCount != pending.changeCount { self.pending = nil }
        return pending != nil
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

    func discard() { pending = nil; lastRestoreFailed = false }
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
