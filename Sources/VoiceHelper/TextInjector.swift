import AppKit
import Carbon

/// Inserts transcribed text at the current caret by faking keyboard input,
/// exactly like commercial dictation apps do. Two strategies:
///  - paste: puts the text on the pasteboard and fakes ⌘V (atomic, works with
///    any Unicode, including Cyrillic; used by Superwhisper too);
///  - type: fakes per-character keystrokes via CGEvent unicode strings.
@MainActor
enum TextInjector {
    private static let restoration = ClipboardRestoration()
    static func restorePendingClipboard() { restoration.restorePending() }

    enum Method: String, CaseIterable, Identifiable {
        case paste
        case type
        var id: String { rawValue }
        var label: String {
            switch self {
            case .paste: return "Paste at cursor (⌘V)"
            case .type: return "Type as keystrokes"
            }
        }
    }

    static func insert(_ text: String, method: Method, restoreClipboard: Bool) async throws {
        try Task.checkCancellation()
        switch method {
        case .paste:
            try paste(text, restoreClipboard: restoreClipboard)
        case .type:
            try await typeOut(text)
        }
    }

    // MARK: - Paste

    private static func paste(_ text: String, restoreClipboard: Bool) throws {
        let pb = NSPasteboard.general
        let previous = try restoreClipboard ? restoration.snapshotBeforeReplacing(pasteboard: pb) : nil
        if !restoreClipboard { restoration.discard() }
        pb.clearContents()
        guard pb.setString(text, forType: .string) else {
            _ = previous?.restore(to: pb, ifUnchanged: pb.changeCount)
            throw PasteboardSnapshot.ReadError()
        }
        let count = pb.changeCount
        postCommandV()
        guard let previous else { return }
        restoration.schedule(previous, pasteboard: pb, changeCount: count)
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        down?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)

        let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        up?.flags = .maskCommand
        up?.post(tap: .cghidEventTap)
    }

    // MARK: - Keystrokes

    static func typeOut(_ text: String, post: (([UniChar]) throws -> Void)? = nil) async throws {
        let source = CGEventSource(stateID: .hidSystemState)
        let emit: ([UniChar]) throws -> Void = post ?? { units in
            var chunk = units
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                throw InjectionError.eventCreation
            }
            down.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        let units = Array(text.utf16)
        var index = 0

        while index < units.count {
            try Task.checkCancellation()
            var length = min(24, units.count - index)
            // Never split a surrogate pair across two events.
            if length < units.count - index {
                let last = units[index + length - 1]
                if (0xD800...0xDBFF).contains(last) { length -= 1 }
            }
            guard length > 0 else { break }

            try emit(Array(units[index..<(index + length)]))

            index += length
            if index < units.count { try await Task.sleep(nanoseconds: 8_000_000) }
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
        var errorDescription: String? { "Could not read the clipboard. Copy its contents again and retry dictation." }
    }
    let items: [[NSPasteboard.PasteboardType: Data]]

    init(pasteboard: NSPasteboard) throws {
        items = try (pasteboard.pasteboardItems ?? []).map { item in
            var representations: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { throw ReadError() }
                representations[type] = data
            }
            return representations
        }
    }

    @discardableResult
    func restore(to pasteboard: NSPasteboard, ifUnchanged count: Int) -> Bool {
        guard pasteboard.changeCount == count else { return false }
        let restored = items.map { representations in
            let item = NSPasteboardItem()
            for (type, data) in representations { item.setData(data, forType: type) }
            return item
        }
        pasteboard.clearContents()
        return restored.isEmpty || pasteboard.writeObjects(restored)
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

    func snapshotBeforeReplacing(pasteboard: NSPasteboard) throws -> PasteboardSnapshot {
        if let pending, pending.pasteboard.name == pasteboard.name,
           pending.changeCount == pasteboard.changeCount { return pending.snapshot }
        restorePending()
        return try PasteboardSnapshot(pasteboard: pasteboard)
    }

    func schedule(_ snapshot: PasteboardSnapshot, pasteboard: NSPasteboard, changeCount: Int) {
        let id = UUID()
        pending = Pending(id: id, snapshot: snapshot, pasteboard: pasteboard, changeCount: changeCount)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            guard self?.pending?.id == id else { return }
            self?.restorePending()
        }
    }

    func restorePending() {
        guard let pending else { return }
        self.pending = nil
        pending.snapshot.restore(to: pending.pasteboard, ifUnchanged: pending.changeCount)
    }

    func discard() { pending = nil }
}
