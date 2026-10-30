import AppKit
import Carbon

/// "Insert and send": a modifier held while stopping presses Return after a
/// successful insertion. ⇧ by default; ⌃ when the stop shortcut itself uses ⇧.
enum SubmitKey {
    static let delayNanoseconds: UInt64 = 120_000_000

    static func modifier(stoppingWith hotkey: Hotkey?) -> CGEventFlags {
        guard let hotkey, hotkey.modifiers & UInt32(shiftKey) != 0 else { return .maskShift }
        return .maskControl
    }

    static func symbol(stoppingWith hotkey: Hotkey?) -> String {
        modifier(stoppingWith: hotkey) == .maskShift ? "⇧" : "⌃"
    }

    static func isHeld(_ flags: CGEventFlags, stoppingWith hotkey: Hotkey?) -> Bool {
        flags.contains(modifier(stoppingWith: hotkey))
    }

    /// A plain Return to the target process (no ⌘, so terminals get Enter).
    static func postReturn(to pid: pid_t) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: false) else { return }
        // The user may still be holding the submit modifier.
        down.flags = []; up.flags = []
        down.postToPid(pid); up.postToPid(pid)
    }
}
