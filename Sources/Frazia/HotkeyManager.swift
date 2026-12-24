import AppKit
import Carbon

enum ShortcutAction: String, CaseIterable, Hashable, Sendable {
    case toggle
    case pushToTalk
    case pasteLast
    case commandPalette

    var title: String {
        switch self {
        case .toggle: return String(localized: "Dictation")
        case .pushToTalk: return String(localized: "Push to talk")
        case .pasteLast: return String(localized: "Paste last dictation")
        case .commandPalette: return String(localized: "Command palette")
        }
    }
}

struct ShortcutConflict: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case system(knownOwner: String?)
        case duplicate(otherAction: ShortcutAction)
        case missingModifier
    }

    let action: ShortcutAction
    let kind: Kind
    let keyDisplay: String

    var tone: Tone {
        switch kind {
        case .system: return .failure
        case .duplicate, .missingModifier: return .attention
        }
    }

    var message: String {
        switch kind {
        case .system(let owner):
            if let owner {
                return String(localized: "\(keyDisplay) is used by \(owner). Choose a different shortcut.")
            }
            return String(localized: "Could not register \(keyDisplay). Choose a different shortcut.")
        case .duplicate(let other):
            return String(localized: "Already assigned to «\(other.title)».")
        case .missingModifier:
            return String(localized: "Add ⌘, ⌥, or ⌃, or press an F-key.")
        }
    }
}

/// A global keyboard shortcut. Key codes are macOS virtual key codes; modifiers
/// are Carbon's (they match NSEvent's raw values only partially, so we convert).
struct Hotkey: Equatable, Codable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32    // carbon: cmdKey/shiftKey/optionKey/controlKey

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + Self.keyName(for: keyCode)
    }

    static let fKeyCodes: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]

    static func isFKey(_ keyCode: UInt32) -> Bool {
        fKeyCodes.contains(keyCode)
    }

    var knownSystemOwner: String? {
        if keyCode == 49 && modifiers == UInt32(cmdKey) {
            return "Spotlight"
        }
        if keyCode == 49 && modifiers == UInt32(controlKey) {
            return String(localized: "input source switching")
        }
        return nil
    }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var m: UInt32 = 0
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        // A bare modifier press is not a shortcut. F-keys are fine without
        // modifiers; anything else needs at least one.
        let isFKey = Self.isFKey(UInt32(event.keyCode))
        guard m != 0 || isFKey else { return nil }
        self.keyCode = UInt32(event.keyCode)
        self.modifiers = m
    }

    static let toggleDefault = Hotkey(keyCode: 49, modifiers: UInt32(optionKey)) // ⌥Space
    static let pasteLastDefault = Hotkey(keyCode: 9, modifiers: UInt32(optionKey | shiftKey)) // ⌥⇧V

    /// First launch with Paste Last Dictation: on when ⌥⇧V is not already one of
    /// the user's own shortcuts, otherwise off until they choose one.
    static func migratedPasteLast(toggle: Hotkey?, pushToTalk: Hotkey?) -> Hotkey? {
        [toggle, pushToTalk].contains(pasteLastDefault) ? nil : pasteLastDefault
    }

    /// The same shortcut as an NSMenuItem key equivalent, for display in menus.
    var menuKeyEquivalent: (key: String, modifiers: NSEvent.ModifierFlags)? {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        let special: [UInt32: Int] = [49: 0x20, 36: 0x0D, 48: 0x09, 51: 0x08, 53: 0x1B,
                                      123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey,
                                      125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey]
        if let scalar = special[keyCode].flatMap({ UnicodeScalar(UInt32($0)) }) { return (String(Character(scalar)), flags) }
        let name = Self.keyName(for: keyCode)
        if name.hasPrefix("F"), let number = Int(name.dropFirst()), (1...20).contains(number),
           let scalar = UnicodeScalar(UInt32(NSF1FunctionKey + number - 1)) {
            return (String(Character(scalar)), flags)
        }
        guard name.count == 1 else { return nil }
        return (name.lowercased(), flags)
    }

    private static func keyName(for code: UInt32) -> String {
        let names: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
            25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O",
            32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'",
            40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
            47: ".", 49: "Space", 50: "`", 51: "⌫", 53: "⎋",
            36: "↩", 48: "⇥", 76: "⌤",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
            105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18",
            80: "F19", 90: "F20",
            123: "←", 124: "→", 125: "↓", 126: "↑",
        ]
        return names[code] ?? "Key\(code)"
    }
}

/// Carbon-based global hotkeys. Works without Accessibility permission and
/// without stealing focus from the frontmost app.
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    var onTogglePressed: (() -> Void)?
    var onToggleReleased: (() -> Void)?
    var onPTTPressed: (() -> Void)?
    var onPTTReleased: (() -> Void)?
    var onPasteLastPressed: (() -> Void)?
    var onCommandPalettePressed: (() -> Void)?

    private var toggleRef: EventHotKeyRef?
    private var pttRef: EventHotKeyRef?
    private var escRef: EventHotKeyRef?
    private var pasteLastRef: EventHotKeyRef?
    private var commandPaletteRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    var onEscPressed: (() -> Void)?

    private let toggleID = EventHotKeyID(signature: OSType(0x56480001), id: 1) // "VH\0\1"
    private let pttID = EventHotKeyID(signature: OSType(0x56480001), id: 2)
    private let escID = EventHotKeyID(signature: OSType(0x56480001), id: 3)
    private let pasteLastID = EventHotKeyID(signature: OSType(0x56480001), id: 4)
    private let commandPaletteID = EventHotKeyID(signature: OSType(0x56480001), id: 5)

    typealias RegisterKey = (Hotkey, EventHotKeyID, UnsafeMutablePointer<EventHotKeyRef?>) -> OSStatus
    private let registerKey: RegisterKey

    init(registerKey: @escaping RegisterKey = { key, id, reference in
        RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, reference)
    }, installHandler: Bool = true) {
        self.registerKey = registerKey
        guard installHandler else { return }
        let pressed = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let released = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyReleased)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return noErr }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                var hkID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hkID
                )
                guard status == noErr else { return noErr }
                let kind = GetEventKind(event)
                log("hotkey event: id=\(hkID.id) kind=\(kind)")
                switch (hkID.id, kind) {
                case (1, UInt32(kEventHotKeyPressed)):
                    DispatchQueue.main.async { manager.onTogglePressed?() }
                case (1, UInt32(kEventHotKeyReleased)):
                    DispatchQueue.main.async { manager.onToggleReleased?() }
                case (2, UInt32(kEventHotKeyPressed)):
                    DispatchQueue.main.async { manager.onPTTPressed?() }
                case (2, UInt32(kEventHotKeyReleased)):
                    DispatchQueue.main.async { manager.onPTTReleased?() }
                case (3, UInt32(kEventHotKeyPressed)):
                    DispatchQueue.main.async { manager.onEscPressed?() }
                case (4, UInt32(kEventHotKeyPressed)):
                    DispatchQueue.main.async { manager.onPasteLastPressed?() }
                case (5, UInt32(kEventHotKeyPressed)):
                    DispatchQueue.main.async { manager.onCommandPalettePressed?() }
                default:
                    break
                }
                return noErr
            },
            2,
            [pressed, released],
            userData,
            &handlerRef
        )
    }

    private(set) var conflicts: [ShortcutAction: ShortcutConflict] = [:]

    @discardableResult
    func registerConflicts(
        toggle: Hotkey?,
        pushToTalk: Hotkey?,
        pasteLast: Hotkey? = nil,
        commandPalette: Hotkey? = nil
    ) -> [ShortcutAction: ShortcutConflict] {
        _ = register(toggle: toggle, pushToTalk: pushToTalk, pasteLast: pasteLast, commandPalette: commandPalette)
        return conflicts
    }

    @discardableResult
    func register(
        toggle: Hotkey?,
        pushToTalk: Hotkey?,
        pasteLast: Hotkey? = nil,
        commandPalette: Hotkey? = nil
    ) -> [String] {
        unregisterAll()
        var failures: [String] = []
        var detected: [ShortcutAction: ShortcutConflict] = [:]
        var pushToTalk = pushToTalk, pasteLast = pasteLast, commandPalette = commandPalette
        if let key = pushToTalk, key == toggle {
            detected[.pushToTalk] = ShortcutConflict(action: .pushToTalk, kind: .duplicate(otherAction: .toggle), keyDisplay: key.display)
            failures.append(String(localized: "\(key.display) is already used to start dictation. Choose a different push-to-talk shortcut."))
            pushToTalk = nil
        }
        if let key = pasteLast, key == toggle || key == pushToTalk {
            let other: ShortcutAction = key == toggle ? .toggle : .pushToTalk
            detected[.pasteLast] = ShortcutConflict(action: .pasteLast, kind: .duplicate(otherAction: other), keyDisplay: key.display)
            failures.append(String(localized: "\(key.display) is already used for dictation. Choose a different shortcut for Paste Last Dictation."))
            pasteLast = nil
        }
        if let key = commandPalette, key == toggle || key == pushToTalk || key == pasteLast {
            let other: ShortcutAction = key == toggle ? .toggle : (key == pushToTalk ? .pushToTalk : .pasteLast)
            detected[.commandPalette] = ShortcutConflict(action: .commandPalette, kind: .duplicate(otherAction: other), keyDisplay: key.display)
            failures.append(String(localized: "\(key.display) is already assigned to another action. Choose a different shortcut for Command Palette."))
            commandPalette = nil
        }
        if let toggle {
            let status = registerKey(toggle, toggleID, &toggleRef)
            if status != noErr {
                detected[.toggle] = ShortcutConflict(action: .toggle, kind: .system(knownOwner: toggle.knownSystemOwner), keyDisplay: toggle.display)
                failures.append(String(localized: "Could not register \(toggle.display). Choose a different shortcut (error \(status))."))
            }
            log("hotkey '\(toggle.display)' registered: \(status == noErr ? "ok" : "failed (\(status))")")
        }
        if let pushToTalk {
            let status = registerKey(pushToTalk, pttID, &pttRef)
            if status != noErr {
                detected[.pushToTalk] = ShortcutConflict(action: .pushToTalk, kind: .system(knownOwner: pushToTalk.knownSystemOwner), keyDisplay: pushToTalk.display)
                failures.append(String(localized: "Could not register \(pushToTalk.display). Choose a different shortcut (error \(status))."))
            }
            log("push-to-talk '\(pushToTalk.display)' registered: \(status == noErr ? "ok" : "failed (\(status))")")
        }
        if let pasteLast {
            let status = registerKey(pasteLast, pasteLastID, &pasteLastRef)
            if status != noErr {
                detected[.pasteLast] = ShortcutConflict(action: .pasteLast, kind: .system(knownOwner: pasteLast.knownSystemOwner), keyDisplay: pasteLast.display)
                failures.append(String(localized: "Could not register \(pasteLast.display). Choose a different shortcut (error \(status))."))
            }
            log("paste-last '\(pasteLast.display)' registered: \(status == noErr ? "ok" : "failed (\(status))")")
        }
        if let commandPalette {
            let status = registerKey(commandPalette, commandPaletteID, &commandPaletteRef)
            if status != noErr {
                detected[.commandPalette] = ShortcutConflict(action: .commandPalette, kind: .system(knownOwner: commandPalette.knownSystemOwner), keyDisplay: commandPalette.display)
                failures.append(String(localized: "Could not register \(commandPalette.display). Choose a different shortcut (error \(status))."))
            }
            log("command-palette '\(commandPalette.display)' registered: \(status == noErr ? "ok" : "failed (\(status))")")
        }
        conflicts = detected
        return failures
    }

    private func unregisterAll() {
        if let toggleRef { UnregisterEventHotKey(toggleRef) }
        if let pttRef { UnregisterEventHotKey(pttRef) }
        if let escRef { UnregisterEventHotKey(escRef) }
        if let pasteLastRef { UnregisterEventHotKey(pasteLastRef) }
        if let commandPaletteRef { UnregisterEventHotKey(commandPaletteRef) }
        commandPaletteRef = nil
        pasteLastRef = nil
        toggleRef = nil
        pttRef = nil
        escRef = nil
    }

    /// Esc is registered while recording, recognizing, or inserting text —
    /// global key monitors need Accessibility, Carbon hotkeys do not.
    func setCancelEnabled(_ enabled: Bool) {
        if enabled, escRef == nil {
            let status = RegisterEventHotKey(
                53, 0, escID,
                GetApplicationEventTarget(), 0, &escRef
            )
            log("cancel hotkey (esc): \(status == noErr ? "ok" : "failed (\(status))")")
        } else if !enabled, let ref = escRef {
            UnregisterEventHotKey(ref)
            escRef = nil
        }
    }
}

/// How the dictation shortcut behaves.
enum HotkeyMode: String, CaseIterable, Identifiable, Sendable {
    /// Tap to toggle, hold to talk — one key for both.
    case pressAndHold
    case toggleOnly
    /// The previous behaviour: the shortcut toggles, a second key is push-to-talk.
    case separateKeys
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pressAndHold: return String(localized: "Tap or hold")
        case .toggleOnly: return String(localized: "Tap to start and stop")
        case .separateKeys: return String(localized: "Separate keys")
        }
    }
    var summary: String {
        switch self {
        case .pressAndHold: return String(localized: "Tap to start and tap again to stop, or hold while speaking and release to insert.")
        case .toggleOnly: return String(localized: "Press once to start, press again to stop.")
        case .separateKeys: return String(localized: "The dictation shortcut toggles; a second shortcut works while held.")
        }
    }

    /// People who already set up push-to-talk keep their two keys.
    static func migrated(stored: String?, hasPushToTalk: Bool) -> HotkeyMode {
        if let stored, let mode = HotkeyMode(rawValue: stored) { return mode }
        return hasPushToTalk ? .separateKeys : .pressAndHold
    }
}

/// One key, two gestures: recording starts on press so no words are lost;
/// a release before `threshold` keeps recording (toggle), a later release
/// stops it (push-to-talk). A press while recording stops.
struct PressAndHold: Equatable {
    static let threshold: TimeInterval = 0.3
    enum Action: Equatable { case start, stop, none }

    private(set) var pressedAt: Date?
    private(set) var keyDown = false

    mutating func press(at now: Date, idle: Bool, recording: Bool) -> Action {
        guard !keyDown else { return .none } // key repeat
        keyDown = true
        if idle { pressedAt = now; return .start }
        pressedAt = nil
        return recording ? .stop : .none
    }

    mutating func release(at now: Date, recording: Bool) -> Action {
        keyDown = false
        guard let start = pressedAt else { return .none }
        pressedAt = nil
        guard recording else { return .none }
        return now.timeIntervalSince(start) >= Self.threshold ? .stop : .none
    }

    /// Held long enough that releasing will stop and insert.
    func isHolding(at now: Date) -> Bool {
        guard keyDown, let pressedAt else { return false }
        return now.timeIntervalSince(pressedAt) >= Self.threshold
    }

    mutating func reset() { pressedAt = nil; keyDown = false }
}
