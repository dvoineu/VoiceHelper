import AppKit
import ApplicationServices
import Carbon
import IOKit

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
    /// One line for the overlay capsule, where `message` would be clipped.
    var shortMessage: String {
        switch self {
        case .focusChanged: return String(localized: "The insertion point moved")
        case .permissionDenied: return String(localized: "Accessibility access is unavailable")
        case .secureField: return String(localized: "Secure fields are not supported")
        case .notEditable: return String(localized: "The field is not editable")
        case .unknownTarget: return String(localized: "The text field could not be identified")
        case .eventCreation: return String(localized: "Keyboard events could not be created")
        case .clipboardRead: return String(localized: "The clipboard could not be saved")
        case .clipboardWrite: return String(localized: "The clipboard could not be updated")
        case .previousPastePending: return String(localized: "A previous paste is still pending")
        case .cancelled: return String(localized: "Insertion was cancelled")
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
    /// Overlay text: the actionable reason only, never the recovery instructions.
    var shortMessage: String {
        switch self {
        case .inserted: return String(localized: "Text inserted")
        case .attemptedUnverified: return String(localized: "Insertion not confirmed")
        case .requiresManualCopy(let r), .failed(let r), .typingInterrupted(_, let r): return r.shortMessage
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
    /// True when the field was recovered without AX focus and the client placed
    /// the caret itself. Never part of identity comparisons: the same field may
    /// arrive focused on one capture and inferred on another.
    var inferred: Bool = false
    /// False when the app reports no editable signals (Terminal.app): its AX
    /// selection follows program output, not the input cursor, so a moved
    /// selection is no evidence that the insertion point changed.
    var caretTracked: Bool = true

    func sameField(_ other: Self) -> Bool {
        pid == other.pid && bundleID == other.bundleID && fieldIdentifier == other.fieldIdentifier
            && documentContext == other.documentContext && CFEqual(element, other.element)
            && ((window == nil && other.window == nil) || (window != nil && other.window != nil && CFEqual(window!, other.window!)))
    }
    func matches(_ other: Self) -> Bool { sameField(other) && selection == other.selection }

    /// Return must stay in the same field, with the caret immediately after
    /// the inserted UTF-16 range, even if insertion used relaxed targeting.
    func canSubmit(_ current: Self, insertedUTF16: Int) -> Bool {
        guard caretTracked, current.caretTracked, !current.inferred,
              editable, !secure, current.editable, !current.secure, sameField(current),
              let before = selection, before.location >= 0, insertedUTF16 > 0,
              before.location < NSNotFound - insertedUTF16 else { return false }
        return current.selection == NSRange(location: before.location + insertedUTF16, length: 0)
    }
}

enum InsertionDestination: Sendable {
    case target(InsertionTarget), manual(InsertionReason)
}

/// Raw AX rects (top-left origin) for placing the overlay near the text.
struct OverlayRects: Sendable {
    var caret: CGRect?
    var field: CGRect?
}

extension InsertionTarget {
    func overlayRects() async -> OverlayRects { await AXInsertionProbe.shared.overlayRects(self) }
}

/// Pure target-choice rules for recovery walks; the probe supplies the counts.
/// A focused field always wins; without focus only a single candidate may be
/// inferred, and only the caller decides whether inference is allowed at all.
enum TargetRecovery: Equatable {
    enum Decision: Equatable { case focusedTarget, onlyCandidate, refuse }
    static let textRoles = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String]
    static let webAreaRole = "AXWebArea"
    /// Electron on macOS 14+ delays `enableScreenReaderCompleteMode` by 2.0s
    /// after `AXManualAccessibility = true` before exposing `AXWebArea`.
    static let accessibilityActivationAttempts = 10
    static let accessibilityActivationIntervalMicroseconds: useconds_t = 250_000

    /// Validates that the target process is still the focused application,
    /// falling back to `kAXFrontmostAttribute` on the application element when
    /// the system-wide `kAXFocusedApplicationAttribute` query fails.
    static func validateFrontmostApp(targetPID: pid_t, systemFocusedPID: pid_t?, appFrontmost: Bool?) -> InsertionReason? {
        if let systemFocusedPID {
            return systemFocusedPID == targetPID ? nil : .focusChanged
        }
        switch appFrontmost {
        case true: return nil
        case false: return .focusChanged
        case nil: return .unknownTarget
        }
    }

    /// A focused text field can receive dictation even when the app omits
    /// editable signals (Terminal.app reports none); the caret must be known.
    static func deliverable(role: String?, enabled: Bool) -> Bool {
        guard let role, textRoles.contains(role) else { return false }
        return enabled
    }
    /// A field without focus may be inferred only when it is clearly editable.
    static func inferable(role: String?, enabled: Bool, editable: Bool) -> Bool {
        deliverable(role: role, enabled: enabled) && editable
    }

    /// Decides whether initial recovery may infer a single unfocused text field.
    /// Strict re-validation (`recovery == false`) never infers. When the app
    /// reports no focused UI element at all (`hasFocusedElement == false`),
    /// inference is allowed only when the window contains an `AXWebArea`.
    static func canInfer(recovery: Bool, hasFocusedElement: Bool, containerEditable: Bool, hasWebArea: Bool) -> Bool {
        guard recovery else { return false }
        return hasFocusedElement ? !containerEditable : hasWebArea
    }

    /// Runs `collect()`, and if initial recovery sees no text fields, enables
    /// `AXManualAccessibility` once and polls until a field appears or the
    /// activation window expires.
    static func collectWithAccessibilityActivation<T>(
        enableAccessibility: Bool,
        attempts: Int = accessibilityActivationAttempts,
        isActive: () -> Bool = { true },
        collect: () -> T,
        isEmpty: (T) -> Bool,
        activate: () -> Void,
        wait: () -> Void
    ) -> T {
        var result = collect()
        guard enableAccessibility, isEmpty(result), attempts > 0, isActive() else { return result }
        activate()
        for _ in 0..<attempts {
            guard isActive() else { break }
            wait()
            guard isActive() else { break }
            result = collect()
            if !isEmpty(result) { break }
        }
        return result
    }

    /// Who holds macOS Secure Event Input. The flag is system-wide: a password
    /// field in a browser, a password manager or Terminal's Secure Keyboard
    /// Entry turns it on for every app, and Chromium/Electron apps sometimes
    /// leave it on after a password prompt closes.
    enum SecureInputOwner: Equatable { case off, otherApp, targetApp, unknown }

    static func secureInputOwner(enabled: Bool, ownerPID: pid_t?, targetPID: pid_t) -> SecureInputOwner {
        guard enabled else { return .off }
        guard let ownerPID, ownerPID > 0 else { return .unknown }
        return ownerPID == targetPID ? .targetApp : .otherApp
    }

    /// Another app's secure input says nothing about the target field, whose
    /// own AX subrole is still checked. When the target app holds it, the AX
    /// tree decides: Electron apps (Antigravity, VS Code, Claude) keep secure
    /// input on with no password field in focus, so a field is refused only
    /// when a focused `AXSecureTextField` is found, and inference additionally
    /// needs a completely read tree. An unknown owner refuses.
    static func secureInputPolicy(_ owner: SecureInputOwner) -> (refuse: Bool, requireCompleteTree: Bool) {
        switch owner {
        case .off, .otherApp: return (false, false)
        case .targetApp: return (false, true)
        case .unknown: return (true, false)
        }
    }

    /// A point inside the field that none of `covered` overlaps: the centre
    /// first, then points along the vertical middle and the top and bottom
    /// thirds. Nil when the field is fully covered.
    static func clickPoint(in field: CGRect, avoiding covered: [CGRect]) -> CGPoint? {
        guard field.width > 1, field.height > 1 else { return nil }
        let xs: [CGFloat] = [0.5, 0.15, 0.85, 0.3, 0.7, 0.05, 0.95]
        let ys: [CGFloat] = [0.5, 0.25, 0.75]
        for y in ys {
            for x in xs {
                let point = CGPoint(x: field.minX + field.width * x, y: field.minY + field.height * y)
                if !covered.contains(where: { $0.contains(point) }) { return point }
            }
        }
        return nil
    }

    static func decide(focused: Int, candidates: Int) -> Decision {
        if focused == 1 { return .focusedTarget }
        if focused == 0 && candidates == 1 { return .onlyCandidate }
        return .refuse
    }
}

/// A successful AX setter is still not proof of the text in the field.
enum AXWriteResult: Equatable, Sendable {
    case accepted, refused(InsertionReason), uncertain

    init(_ status: AXError) {
        switch status {
        case .success: self = .accepted
        case .apiDisabled: self = .refused(.permissionDenied)
        case .invalidUIElement: self = .refused(.focusChanged)
        case .attributeUnsupported, .illegalArgument, .notImplemented: self = .refused(.notEditable)
        default: self = .uncertain // A timed-out setter may already have written the text.
        }
    }
}

@MainActor
struct InsertionClient {
    /// Initial targeting: may recover a field the app's focus reporting hides.
    var capture: () async -> InsertionDestination
    /// Strict re-validation during delivery: resolves only the focused field and
    /// never recovers, infers or clicks a target. Nil falls back to `capture`.
    var recapture: (() async -> InsertionDestination)? = nil
    var replace: (InsertionTarget, String, SessionLease) async -> AXWriteResult
    var verify: (InsertionTarget, String, SessionLease) async -> Bool
    var preparePaste: (pid_t) throws -> (() -> Void)
    var postUnicode: ([UniChar], pid_t) throws -> Void
    var waitForNextKeystroke: () async throws -> Void = { try await Task.sleep(nanoseconds: 8_000_000) }
    var writeClipboard: (String, NSPasteboard, PasteboardSnapshot) throws -> ClipboardReplacement = { try ClipboardWriter.copy($0, to: $1, snapshot: $2) }

    static var system: Self {
        .init(capture: { await frontmostDestination(recovering: true) },
              recapture: { await frontmostDestination(recovering: false) },
              replace: { target, text, lease in await AXInsertionProbe.shared.replace(target, text: text, lease: lease) },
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

    private static func frontmostDestination(recovering: Bool) async -> InsertionDestination {
        guard Permissions.accessibilityTrusted else { return .manual(.permissionDenied) }
        guard let app = NSWorkspace.shared.frontmostApplication else { return .manual(.unknownTarget) }
        let probe = AXInsertionProbe.shared
        let result = recovering
            ? await probe.recover(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
            : await probe.capture(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return .manual(.focusChanged) }
        return result
    }
}

private final class AXInsertionProbe: @unchecked Sendable {
    static let shared = AXInsertionProbe()
    private let queue = DispatchQueue(label: "frazia.insertion.ax", qos: .userInitiated)
    private func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: body()) } }
    }
    func capture(pid: pid_t, bundleID: String?) async -> InsertionDestination {
        await run { Self.captureSync(pid: pid, bundleID: bundleID, recovery: false) }
    }
    /// Initial targeting: may recover a field the app's focus reporting hides and
    /// place the caret into it once. Strict re-validation never does either.
    func recover(pid: pid_t, bundleID: String?) async -> InsertionDestination {
        let lease = SessionLease()
        return await withTaskCancellationHandler {
            await run {
                Self.captureSync(pid: pid, bundleID: bundleID, recovery: true, isActive: { (try? lease.check()) != nil })
            }
        } onCancel: { lease.cancel() }
    }
    private static func captureSync(pid: pid_t, bundleID: String?, recovery: Bool,
                                    isActive: () -> Bool = { true }) -> InsertionDestination {
        guard isActive() else { return .manual(.cancelled) }
        guard AXIsProcessTrusted() else { return .manual(.permissionDenied) }
        let secureInput = SecureInput.owner(targetPID: pid)
        let securePolicy = TargetRecovery.secureInputPolicy(secureInput)
        if secureInput != .off { SecureInput.report(secureInput, recovery: recovery) }
        if securePolicy.refuse { return .manual(.secureField) }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.05)
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.05)
        let systemFocusedPID: pid_t? = elementAttribute(system, kAXFocusedApplicationAttribute).flatMap { front in
            var frontPID: pid_t = 0
            return AXUIElementGetPid(front, &frontPID) == .success ? frontPID : nil
        }
        let appFrontmost = systemFocusedPID == nil ? (attribute(app, kAXFrontmostAttribute) as? Bool) : nil
        if let refusal = TargetRecovery.validateFrontmostApp(targetPID: pid, systemFocusedPID: systemFocusedPID, appFrontmost: appFrontmost) {
            return .manual(refusal)
        }
        let window = elementAttribute(app, kAXFocusedWindowAttribute)
        let document = window.flatMap { attribute($0, kAXDocumentAttribute) as? String }
        guard let element = elementAttribute(app, kAXFocusedUIElementAttribute) else {
            // Chromium-family apps often report no focused element while their
            // tree still marks the real text field as focused or exposes a
            // single editable field inside AXWebArea.
            return recoverFromTree(pid: pid, bundleID: bundleID, app: app, window: window, document: document,
                                   recovery: recovery, hasFocusedElement: false, containerEditable: false,
                                   secureInputHeld: securePolicy.requireCompleteTree, refusal: .unknownTarget, isActive: isActive)
        }
        _ = AXUIElementSetMessagingTimeout(element, 0.05)
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(element, &actualPID) == .success, actualPID == pid else { return .manual(.unknownTarget) }
        let role = attribute(element, kAXRoleAttribute) as? String
        let secure = (attribute(element, kAXSubroleAttribute) as? String) == (kAXSecureTextFieldSubrole as String)
        if secure { return .manual(.secureField) }
        let writable = settable(element, kAXSelectedTextAttribute)
        let editable = (attribute(element, "AXEditable") as? Bool) == true || writable || settable(element, kAXValueAttribute)
        let enabled = (attribute(element, kAXEnabledAttribute) as? Bool) != false
        if TargetRecovery.textRoles.contains(role ?? "") {
            // Focused text fields are deliverable even when the app omits
            // editable signals (Terminal.app reports none).
            guard TargetRecovery.deliverable(role: role, enabled: enabled) else { return .manual(.notEditable) }
            return .target(.init(pid: pid, bundleID: bundleID, element: element,
                                 window: window,
                                 selection: selection(element), editable: true, secure: false, axWritable: writable,
                                 fieldIdentifier: attribute(element, kAXIdentifierAttribute) as? String, documentContext: document,
                                 caretTracked: editable))
        }
        // Focus sits on a container (Chromium web areas). Recover another
        // field only when the container is not an editing surface itself, so
        // a focused editor with an unexposed caret is never retargeted.
        return recoverFromTree(pid: pid, bundleID: bundleID, app: app, window: window, document: document,
                               recovery: recovery, hasFocusedElement: true, containerEditable: editable,
                               secureInputHeld: securePolicy.requireCompleteTree, refusal: .notEditable, isActive: isActive)
    }
    private struct RecoveredField {
        let element: AXUIElement
        let writable: Bool
        let selection: NSRange
    }
    /// Walks the focused window for text fields the focus attribute hides.
    /// A focused field always wins; a single candidate is used only when the
    /// caller allows inference and the tree was read completely.
    private static func recoverFromTree(pid: pid_t, bundleID: String?, app: AXUIElement,
                                        window: AXUIElement?, document: String?,
                                        recovery: Bool, hasFocusedElement: Bool, containerEditable: Bool,
                                        secureInputHeld: Bool, refusal: InsertionReason, isActive: () -> Bool) -> InsertionDestination {
        func collect() -> (focusedFields: [RecoveredField], inferable: [RecoveredField], hasWebArea: Bool, focusedSecure: Bool, incomplete: Bool) {
            var focusedFields: [RecoveredField] = [], inferable: [RecoveredField] = []
            var hasWebArea = false, focusedSecure = false, incomplete = false, scanned = 0
            func walk(_ element: AXUIElement, depth: Int) {
                scanned += 1
                guard scanned <= 20_000, depth <= 64, isActive() else { return }
                if let role = attribute(element, kAXRoleAttribute) as? String {
                    if role == TargetRecovery.webAreaRole { hasWebArea = true }
                    let isSecure = (attribute(element, kAXSubroleAttribute) as? String) == (kAXSecureTextFieldSubrole as String)
                    if isSecure, (attribute(element, kAXFocusedAttribute) as? Bool) == true { focusedSecure = true }
                    if !isSecure, let range = selection(element) {
                        let writable = settable(element, kAXSelectedTextAttribute)
                        let editable = (attribute(element, "AXEditable") as? Bool) == true || writable || settable(element, kAXValueAttribute)
                        let enabled = (attribute(element, kAXEnabledAttribute) as? Bool) != false
                        let node = RecoveredField(element: element, writable: writable, selection: range)
                        if (attribute(element, kAXFocusedAttribute) as? Bool) == true,
                           TargetRecovery.deliverable(role: role, enabled: enabled) {
                            focusedFields.append(node)
                        } else if TargetRecovery.inferable(role: role, enabled: enabled, editable: editable) {
                            inferable.append(node)
                        }
                    }
                }
                let (error, children) = children(element)
                if error == .cannotComplete { incomplete = true }
                for child in children { walk(child, depth: depth + 1) }
            }
            walk(window ?? app, depth: 0)
            return (focusedFields, inferable, hasWebArea, focusedSecure, incomplete)
        }
        // Electron/VS Code-family apps keep their AX tree off until an
        // accessibility client announces itself, and Electron on macOS 14+
        // delays `enableScreenReaderCompleteMode` by 2.0s. Only the initial
        // capture pays for this: strict re-validation runs before every chunk.
        let (focusedFields, inferable, hasWebArea, focusedSecure, incomplete) = TargetRecovery.collectWithAccessibilityActivation(
            enableAccessibility: recovery,
            isActive: isActive,
            collect: collect,
            isEmpty: { $0.focusedFields.isEmpty && $0.inferable.isEmpty },
            activate: { _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) },
            wait: { usleep(TargetRecovery.accessibilityActivationIntervalMicroseconds) }
        )
        guard isActive() else { return .manual(.cancelled) }
        // A focused password field anywhere in the window wins over any
        // recovered or inferred field.
        if focusedSecure { return .manual(.secureField) }
        if secureInputHeld, incomplete, focusedFields.isEmpty { return .manual(.secureField) }
        let allowInference = TargetRecovery.canInfer(
            recovery: recovery,
            hasFocusedElement: hasFocusedElement,
            containerEditable: containerEditable,
            hasWebArea: hasWebArea
        )
        func makeTarget(_ node: RecoveredField, inferred: Bool, selection: NSRange? = nil) -> InsertionTarget {
            .init(pid: pid, bundleID: bundleID, element: node.element, window: window,
                  selection: selection ?? node.selection, editable: true, secure: false, axWritable: node.writable,
                  fieldIdentifier: attribute(node.element, kAXIdentifierAttribute) as? String,
                  documentContext: document, inferred: inferred)
        }
        switch TargetRecovery.decide(focused: focusedFields.count, candidates: inferable.count) {
        case .focusedTarget:
            guard let node = focusedFields.first else { return .manual(refusal) }
            return .target(makeTarget(node, inferred: false))
        case .onlyCandidate:
            guard allowInference, !incomplete, let node = inferable.first else { return .manual(refusal) }
            let placed = establishCaretSync(element: node.element, fallback: node.selection) {
                isActive() && (attribute(app, kAXFrontmostAttribute) as? Bool) == true
            }
            return .target(makeTarget(node, inferred: true, selection: placed))
        case .refuse:
            return .manual(refusal)
        }
    }
    /// Places the caret at the end of a recovered field so caret-following
    /// delivery (paste, keystrokes) lands in it, and returns the fresh selection
    /// for later strict re-validation.
    private static func establishCaretSync(element: AXUIElement, fallback: NSRange?, isActive: () -> Bool) -> NSRange? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return fallback }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        guard extent.width > 1, extent.height > 1, let source = CGEventSource(stateID: .hidSystemState) else { return fallback }
        // The click must land on the field, never on Frazia's own overlay:
        // a click on it activates Frazia and the paste then has no target.
        guard let center = TargetRecovery.clickPoint(in: CGRect(origin: point, size: extent),
                                                     avoiding: ownWindowFrames()) else {
            if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log("insertion AX: field covered by own window, no click") }
            return fallback
        }
        guard isActive() else { return fallback }
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
        guard isActive() else { return fallback }
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(50_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left)?.post(tap: .cghidEventTap)
        // The click is processed asynchronously by the target app: a caret set
        // too early is reverted when the click finally lands. Wait for focus,
        // then keep placing the caret until it survives a full round trip.
        for _ in 0..<10 {
            usleep(50_000)
            guard isActive() else { return fallback }
            if (attribute(element, kAXFocusedAttribute) as? Bool) == true { break }
        }
        if let length = attribute(element, "AXNumberOfCharacters") as? Int, length >= 0 {
            for _ in 0..<4 {
                guard isActive() else { return fallback }
                var end = CFRange(location: length, length: 0)
                guard let value = AXValueCreate(.cfRange, &end),
                      AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success else { break }
                usleep(150_000)
                if let current = selection(element), current.location == length, current.length == 0 { return current }
            }
        }
        // Cmd+Down is the fallback move to the end of the text. It is posted to
        // the HID tap because pid-targeted arrow keys are ignored by web
        // editors, and repeated only while the caret keeps advancing.
        var previous: NSRange?
        for _ in 0..<3 {
            guard isActive() else { return fallback }
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_DownArrow), keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_DownArrow), keyDown: false) else { break }
            down.flags = .maskCommand; up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            usleep(50_000)
            up.post(tap: .cghidEventTap)
            usleep(120_000)
            let current = selection(element)
            if let current, let previous, current == previous { break }
            previous = current
        }
        return selection(element) ?? fallback
    }
    /// On-screen windows of this process in global top-left coordinates
    /// (the overlay panel, a settings window).
    private static func ownWindowFrames() -> [CGRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let me = getpid()
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }
    private static func children(_ element: AXUIElement) -> (AXError, [AXUIElement]) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        guard error == .success, let list = value as? [AXUIElement] else { return (error, []) }
        return (.success, list)
    }
    /// Overlay placement only: reads the caret and field rects, never changes
    /// focus, selection or AX settings in the target app.
    func overlayRects(_ target: InsertionTarget) async -> OverlayRects {
        await run {
            _ = AXUIElementSetMessagingTimeout(target.element, 0.05)
            return OverlayRects(caret: Self.caretBounds(target), field: Self.frame(target.element))
        }
    }
    private static func caretBounds(_ target: InsertionTarget) -> CGRect? {
        guard let current = selection(target.element) ?? target.selection else { return nil }
        var ranges = [CFRange(location: current.location, length: current.length)]
        if current.length == 0, current.location > 0 { ranges.append(CFRange(location: current.location - 1, length: 1)) }
        for var range in ranges {
            guard let value = AXValueCreate(.cfRange, &range) else { continue }
            var raw: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(target.element, kAXBoundsForRangeParameterizedAttribute as CFString, value, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { continue }
            var rect = CGRect.zero
            guard AXValueGetValue(raw as! AXValue, .cgRect, &rect), rect.height > 0 else { continue }
            // The previous character's box: the caret sits on its trailing edge.
            if current.length == 0, range.length == 1 { rect = CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height) }
            return rect
        }
        return nil
    }
    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }
    func replace(_ target: InsertionTarget, text: String, lease: SessionLease) async -> AXWriteResult {
        await run {
            guard (try? lease.check()) != nil else { return .refused(.cancelled) }
            switch Self.captureSync(pid: target.pid, bundleID: target.bundleID, recovery: false) {
            case .manual(let reason): return .refused(reason)
            case .target(let current):
                guard target.matches(current) else { return .refused(.focusChanged) }
                guard current.axWritable else { return .refused(.notEditable) }
            }
            // Cancellation and the final bounded AX write share a barrier.
            // Cancelling waits at most this element's 50ms IPC timeout.
            return (try? lease.withActive {
                let status = AXUIElementSetAttributeValue(target.element, kAXSelectedTextAttribute as CFString, text as CFString)
                if ProcessInfo.processInfo.environment["VH_INSERTION_TRACE"] == "1" { log("insertion AX status: \(status.rawValue)") }
                return AXWriteResult(status)
            }) ?? .refused(.cancelled)
        }
    }
    func verify(_ target: InsertionTarget, text: String, lease: SessionLease) async -> Bool {
        await run {
            guard (try? lease.check()) != nil else { return false }
            guard let before = target.selection, before.location >= 0, before.location <= Int.max - text.utf16.count, text.utf16.count <= 32768,
                  AXIsProcessTrusted(), !TargetRecovery.secureInputPolicy(SecureInput.owner(targetPID: target.pid)).refuse,
                  case .target(let current) = Self.captureSync(pid: target.pid, bundleID: target.bundleID, recovery: false), target.sameField(current),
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

/// Reads which process holds Secure Event Input from the console user's
/// IORegistry entry (`kCGSSessionSecureInputPID`), the same source `ioreg`
/// shows. Returns nil when the flag is on but the owner cannot be read.
enum SecureInput {
    static func owner(targetPID: pid_t) -> TargetRecovery.SecureInputOwner {
        let enabled = IsSecureEventInputEnabled()
        return TargetRecovery.secureInputOwner(enabled: enabled, ownerPID: enabled ? ownerPID() : nil, targetPID: targetPID)
    }

    static func ownerPID() -> pid_t? {
        let root = IORegistryGetRootEntry(0)
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let raw = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let users = raw as? [[String: Any]] else { return nil }
        for user in users {
            if let pid = (user["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0 { return pid }
        }
        return nil
    }

    /// Logged once per initial capture so an intermittent refusal can be
    /// traced to the app that holds secure input. No field content is logged.
    static func report(_ owner: TargetRecovery.SecureInputOwner, recovery: Bool) {
        guard recovery else { return }
        let pid = ownerPID()
        let name = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "unknown"
        log("secure input is on: owner \(name) (pid \(pid.map(String.init) ?? "?")), \(owner)")
    }
}
