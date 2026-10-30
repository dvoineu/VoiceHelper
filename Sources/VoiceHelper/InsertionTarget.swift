import AppKit
import ApplicationServices
import Carbon

enum InsertionReason: String, Codable, Sendable {
    case focusChanged, permissionDenied, secureField, notEditable, unknownTarget
    case eventCreation, clipboardRead, clipboardWrite, previousPastePending, cancelled
    var message: String {
        switch self {
        case .focusChanged: return String(localized: "The app or insertion point changed. Copy the text from Dictations.")
        case .permissionDenied: return String(localized: "Accessibility access is unavailable. Copy the text from Dictations.")
        case .secureField: return String(localized: "Automatic insertion is disabled in secure fields. Copy the text from Dictations.")
        case .notEditable: return String(localized: "The original field is not editable. Copy the text from Dictations.")
        case .unknownTarget: return String(localized: "The original text field could not be identified. Copy the text from Dictations.")
        case .eventCreation: return String(localized: "Keyboard events could not be created. Copy the text from Dictations.")
        case .clipboardRead: return String(localized: "The clipboard could not be saved safely. Select the text in Dictations to copy it manually.")
        case .clipboardWrite: return String(localized: "The clipboard could not be updated. Select the text in Dictations to copy it manually.")
        case .previousPastePending: return String(localized: "A previous paste is still unconfirmed. Check the destination, then restore the clipboard or copy text manually.")
        case .cancelled: return String(localized: "Insertion was cancelled. Check the destination before copying text from Dictations.")
        }
    }
}

/// Counts dispatched UTF-16 units, never confirmed characters in the destination.
struct TypingProgress: Codable, Equatable, Sendable {
    let sentUTF16: Int
    let totalUTF16: Int
    var isValid: Bool { sentUTF16 > 0 && totalUTF16 >= sentUTF16 }
}

enum InsertionOutcome: Equatable, Sendable {
    case inserted, attemptedUnverified
    case requiresManualCopy(InsertionReason), failed(InsertionReason)
    case typingInterrupted(TypingProgress, InsertionReason)
    var code: String {
        switch self {
        case .inserted: return "inserted"
        case .attemptedUnverified: return "attemptedUnverified"
        case .requiresManualCopy: return "requiresManualCopy"
        case .failed: return "failed"
        case .typingInterrupted: return "typingInterrupted"
        }
    }
    var reason: InsertionReason? {
        switch self { case .requiresManualCopy(let r), .failed(let r), .typingInterrupted(_, let r): return r; default: return nil }
    }
    var typingProgress: TypingProgress? {
        if case .typingInterrupted(let progress, _) = self { return progress }; return nil
    }
    /// Only a delivered-or-attempted paste counts as success. Everything that needs
    /// the user to copy the text is a failure, whatever its wording.
    var isFailure: Bool {
        switch self {
        case .inserted, .attemptedUnverified: return false
        case .requiresManualCopy, .failed, .typingInterrupted: return true
        }
    }
    var message: String {
        switch self {
        case .inserted: return String(localized: "Text inserted")
        case .attemptedUnverified: return String(localized: "Insertion not confirmed. Check the destination before copying text from Dictations.")
        case .requiresManualCopy(let r), .failed(let r): return r.message
        case .typingInterrupted(_, let r):
            return String(localized: "Typing stopped. Delivery is not confirmed. Check the original app before copying the full result from Dictations to avoid duplicating text.") + " " + r.message
        }
    }
}

/// Immutable AX references; all AX IPC belongs to AXInsertionProbe.queue. Never
/// persisted, never contains the document value or selected text.
struct InsertionTarget: @unchecked Sendable {
    let pid: pid_t
    let bundleID: String?
    let element: AXUIElement
    let window: AXUIElement?
    let selection: NSRange?
    let editable: Bool
    let secure: Bool
    let axWritable: Bool
    var fieldIdentifier: String? = nil
    var documentContext: String? = nil

    func sameField(_ other: Self) -> Bool {
        pid == other.pid && bundleID == other.bundleID && fieldIdentifier == other.fieldIdentifier
            && documentContext == other.documentContext && CFEqual(element, other.element)
            && ((window == nil && other.window == nil) || (window != nil && other.window != nil && CFEqual(window!, other.window!)))
    }
    func matches(_ other: Self) -> Bool { sameField(other) && selection == other.selection }
}

enum InsertionDestination: Sendable {
    case target(InsertionTarget), manual(InsertionReason)
}

@MainActor
struct InsertionClient {
    var capture: () async -> InsertionDestination
    var replace: (InsertionTarget, String, SessionLease) async -> Bool
    var verify: (InsertionTarget, String, SessionLease) async -> Bool
    var preparePaste: (pid_t) throws -> (() -> Void)
    var postUnicode: ([UniChar], pid_t) throws -> Void
    var waitForNextKeystroke: () async throws -> Void = { try await Task.sleep(nanoseconds: 8_000_000) }
    var writeClipboard: (String, NSPasteboard, PasteboardSnapshot) throws -> ClipboardReplacement = { try ClipboardWriter.copy($0, to: $1, snapshot: $2) }

    static var system: Self {
        .init(capture: {
            guard Permissions.accessibilityTrusted else { return .manual(.permissionDenied) }
            guard !IsSecureEventInputEnabled() else { return .manual(.secureField) }
            guard let app = NSWorkspace.shared.frontmostApplication else { return .manual(.unknownTarget) }
            let result = await AXInsertionProbe.shared.capture(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return .manual(.focusChanged) }
            return result
        }, replace: { target, text, lease in await AXInsertionProbe.shared.replace(target, text: text, lease: lease) },
              verify: { target, text, lease in await AXInsertionProbe.shared.verify(target, text: text, lease: lease) },
              preparePaste: { pid in
            guard let source = CGEventSource(stateID: .hidSystemState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { throw TextInjector.InjectionError.eventCreation }
            down.flags = .maskCommand; up.flags = .maskCommand
            return { down.postToPid(pid); up.postToPid(pid) }
        }, postUnicode: { units, pid in
            guard let source = CGEventSource(stateID: .hidSystemState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { throw TextInjector.InjectionError.eventCreation }
            var copy = units
            down.keyboardSetUnicodeString(stringLength: copy.count, unicodeString: &copy)
            down.postToPid(pid); up.postToPid(pid)
        })
    }
}

private final class AXInsertionProbe: @unchecked Sendable {
    static let shared = AXInsertionProbe()
    private let queue = DispatchQueue(label: "voicehelper.insertion.ax", qos: .userInitiated)
    private func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: body()) } }
    }
    func capture(pid: pid_t, bundleID: String?) async -> InsertionDestination {
        await run { Self.captureSync(pid: pid, bundleID: bundleID) }
    }
    private static func captureSync(pid: pid_t, bundleID: String?) -> InsertionDestination {
        guard AXIsProcessTrusted() else { return .manual(.permissionDenied) }
        guard !IsSecureEventInputEnabled() else { return .manual(.secureField) }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.05)
        guard let front = elementAttribute(system, kAXFocusedApplicationAttribute) else { return .manual(.unknownTarget) }
        var frontPID: pid_t = 0
        guard AXUIElementGetPid(front, &frontPID) == .success, frontPID == pid else { return .manual(.focusChanged) }
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.05)
        guard let element = elementAttribute(app, kAXFocusedUIElementAttribute) else { return .manual(.unknownTarget) }
        _ = AXUIElementSetMessagingTimeout(element, 0.05)
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(element, &actualPID) == .success, actualPID == pid else { return .manual(.unknownTarget) }
        let role = attribute(element, kAXRoleAttribute) as? String
        let secure = (attribute(element, kAXSubroleAttribute) as? String) == (kAXSecureTextFieldSubrole as String)
        if secure { return .manual(.secureField) }
        let writable = settable(element, kAXSelectedTextAttribute)
        let editable = (attribute(element, "AXEditable") as? Bool) == true || writable || settable(element, kAXValueAttribute)
        let knownRole = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String].contains(role ?? "")
        guard knownRole, editable, (attribute(element, kAXEnabledAttribute) as? Bool) != false else { return .manual(.notEditable) }
        let window = elementAttribute(app, kAXFocusedWindowAttribute)
        let document = window.flatMap { attribute($0, kAXDocumentAttribute) as? String }
        return .target(.init(pid: pid, bundleID: bundleID, element: element,
                             window: window,
                             selection: selection(element), editable: true, secure: false, axWritable: writable,
                             fieldIdentifier: attribute(element, kAXIdentifierAttribute) as? String, documentContext: document))
    }
    func replace(_ target: InsertionTarget, text: String, lease: SessionLease) async -> Bool {
        await run {
            guard (try? lease.check()) != nil else { return false }
            guard case .target(let current) = Self.captureSync(pid: target.pid, bundleID: target.bundleID), target.matches(current) else {
                if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log("insertion AX: target changed before setter") }
                return false
            }
            // Cancellation and the final bounded AX write share a barrier.
            // Cancelling waits at most this element's 50ms IPC timeout.
            return (try? lease.withActive {
                let status = AXUIElementSetAttributeValue(target.element, kAXSelectedTextAttribute as CFString, text as CFString)
                if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log("insertion AX status: \(status.rawValue)") }
                return status == .success
            }) ?? false
        }
    }
    func verify(_ target: InsertionTarget, text: String, lease: SessionLease) async -> Bool {
        await run {
            guard (try? lease.check()) != nil else { return false }
            guard let before = target.selection, before.location >= 0, before.location <= Int.max - text.utf16.count, text.utf16.count <= 32768,
                  AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
                  case .target(let current) = Self.captureSync(pid: target.pid, bundleID: target.bundleID), target.sameField(current),
                  let after = Self.selection(target.element), after.length == 0,
                  after.location == before.location + text.utf16.count else { return false }
            var range = CFRange(location: before.location, length: text.utf16.count)
            guard let value = AXValueCreate(.cfRange, &range) else { return false }
            var actual: CFTypeRef?
            // Consent is checked by TextInjector before this method. Read only
            // the inserted range, never AXValue or the user's selected text.
            return (try? lease.withActive {
                guard AXUIElementCopyParameterizedAttributeValue(target.element, kAXStringForRangeParameterizedAttribute as CFString, value, &actual) == .success else { return false }
                return (actual as? String) == text
            }) ?? false
        }
    }
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let raw = attribute(element, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }
    private static func settable(_ element: AXUIElement, _ name: String) -> Bool {
        var yes: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &yes) == .success && yes.boolValue
    }
    private static func selection(_ element: AXUIElement) -> NSRange? {
        guard let raw = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0,
              range.location != NSNotFound, range.length != NSNotFound, range.length <= Int.max - range.location else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}
