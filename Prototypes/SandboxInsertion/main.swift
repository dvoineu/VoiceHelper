// THROWAWAY PROTOTYPE, Issue #94. This is not the production VoiceHelper app.
// Deliberately no AXUIElement, event monitoring, Apple Events or sandbox exceptions.
import AppKit
import Carbon
import CoreGraphics

@MainActor
final class Probe: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private let output = NSTextView()
    private let payload = NSTextField(string: "VoiceHelper sandbox test — проверка вставки.")
    private let destination = NSPopUpButton()
    private var expectedTestPID: pid_t?
    private var previousClipboard: [NSPasteboardItem]?
    private var ownedClipboardCount: Int?
    private var scheduled: DispatchWorkItem?
    private var handler: EventHandlerRef?
    private var hotkey: EventHotKeyRef?
    private var pressedAt: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let item = NSMenuItem()
        menu.addItem(item)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "Quit Sandbox Insertion Probe"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        NSApp.mainMenu = menu

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 510),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = String(localized: "VoiceHelper — Sandbox Insertion Probe")
        window.isReleasedWhenClosed = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -20)
        ])
        let description = NSTextField(wrappingLabelWithString: String(localized: "Prototype only. Paste into a disposable document. No speech is recorded. Use ⌃⌥⌘V in another app, or start the countdown and focus a text field. Never use a password field or a live message."))
        stack.addArrangedSubview(description)
        stack.addArrangedSubview(payload)
        payload.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        for (title, id) in [("TextEdit", "com.apple.TextEdit"), ("Chrome", "com.google.Chrome"),
                            ("Terminal", "com.apple.Terminal"), ("Antigravity", "com.google.antigravity")] {
            destination.addItem(withTitle: title)
            destination.lastItem?.representedObject = id
        }
        stack.addArrangedSubview(destination)
        let row = NSStackView(views: [button("Check Permissions", #selector(checkPermissions)),
                                     button("Request Paste Permission…", #selector(requestPermission)),
                                     button("Focus Test App and Paste in 5 Seconds", #selector(countdown))])
        row.spacing = 8
        stack.addArrangedSubview(row)
        let recovery = NSStackView(views: [button("Cancel Pending Paste", #selector(cancel)),
                                          button("Copy Test Text", #selector(copyText)),
                                          button("Restore Previous Clipboard", #selector(restoreClipboard))])
        recovery.spacing = 8
        stack.addArrangedSubview(recovery)
        output.isEditable = false
        output.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = NSScrollView()
        scroll.documentView = output
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        stack.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        report("home=\(NSHomeDirectory())")
        report("bundle=\(Bundle.main.bundleIdentifier ?? "unknown")")
        registerHotkey()
        checkPermissions()
    }

    private func button(_ title: String.LocalizationValue, _ selector: Selector) -> NSButton {
        NSButton(title: String(localized: title), target: self, action: selector)
    }

    private func report(_ message: String) {
        output.string += "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        output.scrollToEndOfDocument(nil)
    }

    @objc private func checkPermissions() {
        report("postEventAccess=\(CGPreflightPostEventAccess()); secureInput=\(IsSecureEventInputEnabled())")
    }

    @objc private func requestPermission() {
        report("requestPostEventAccess=\(CGRequestPostEventAccess()); recheck after changing permissions")
    }

    @objc private func countdown() {
        cancel()
        guard let id = destination.selectedItem?.representedObject as? String,
              let target = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else {
            report("Open the selected test app and a disposable document first")
            return
        }
        expectedTestPID = target.processIdentifier
        target.activate(options: [])
        report("Paste scheduled in 5 seconds. Focus a disposable text field.")
        let work = DispatchWorkItem { [weak self] in self?.paste() }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    @objc private func cancel() {
        if scheduled != nil { report("Pending paste cancelled") }
        scheduled?.cancel()
        scheduled = nil
        expectedTestPID = nil
    }

    private func stageClipboard() -> Bool {
        let board = NSPasteboard.general
        // Do not overwrite an outstanding snapshot. User must restore or replace it first.
        if let count = ownedClipboardCount, board.changeCount == count {
            report("Previous test still owns clipboard; restore it before another test")
            return false
        }
        previousClipboard = board.pasteboardItems?.map { item in
            let clone = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { clone.setData(data, forType: type) }
            }
            return clone
        } ?? []
        board.clearContents()
        guard board.setString(payload.stringValue, forType: .string) else {
            // Retain the snapshot for explicit recovery even if staging failed.
            ownedClipboardCount = board.changeCount
            report("Clipboard write failed; restoring previous clipboard")
            restoreClipboard()
            return false
        }
        ownedClipboardCount = board.changeCount
        return true
    }

    @objc private func copyText() {
        if stageClipboard() { report("Test text copied; paste manually. Previous clipboard held only in memory.") }
    }

    @objc private func restoreClipboard() {
        guard let previousClipboard, let count = ownedClipboardCount else {
            report("No clipboard snapshot to restore")
            return
        }
        let board = NSPasteboard.general
        guard board.changeCount == count else {
            self.previousClipboard = nil
            ownedClipboardCount = nil
            report("Clipboard changed elsewhere; snapshot discarded without overwriting newer content")
            return
        }
        board.clearContents()
        if !previousClipboard.isEmpty && !board.writeObjects(previousClipboard) {
            ownedClipboardCount = board.changeCount
            report("Clipboard restoration failed; snapshot retained in memory for retry")
            return
        }
        self.previousClipboard = nil
        ownedClipboardCount = nil
        report("Previous clipboard restored")
    }

    private func paste() {
        scheduled = nil
        guard CGPreflightPostEventAccess() else {
            report("BLOCKED: event-posting permission denied. Clipboard unchanged.")
            return
        }
        guard !IsSecureEventInputEnabled() else {
            report("BLOCKED: system Secure Input active. Clipboard unchanged.")
            return
        }
        guard let target = NSWorkspace.shared.frontmostApplication,
              target.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            report("BLOCKED: focus another app before pasting. Clipboard unchanged.")
            return
        }
        if let expectedTestPID, expectedTestPID != target.processIdentifier {
            report("BLOCKED: test destination lost foreground focus. Clipboard unchanged.")
            self.expectedTestPID = nil
            return
        }
        expectedTestPID = nil
        guard !payload.stringValue.isEmpty else { report("BLOCKED: empty test text"); return }
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else {
            report("Could not create paste events")
            return
        }
        guard stageClipboard() else { return }
        // No Return is posted. No focus restoration or inspection of the destination field.
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        report("Paste events posted to current focus (app=\(target.bundleIdentifier ?? "unknown")). NOT verified; inspect destination. Transcript remains available; clipboard is not auto-restored.")
    }

    private func registerHotkey() {
        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let ref = Unmanaged.passUnretained(self).toOpaque()
        let install = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return noErr }
            let probe = Unmanaged<Probe>.fromOpaque(context).takeUnretainedValue()
            let kind = GetEventKind(event)
            DispatchQueue.main.async { [probe] in
                if kind == UInt32(kEventHotKeyPressed) {
                    probe.pressedAt = Date()
                    probe.report("Global shortcut pressed")
                } else {
                    let held = probe.pressedAt.map { Date().timeIntervalSince($0) } ?? 0
                    probe.pressedAt = nil
                    probe.expectedTestPID = nil
                    probe.report("Global shortcut released; held=\(String(format: "%.2f", held))s")
                    // Allow physical modifiers to be released before synthetic Command-V.
                    let work = DispatchWorkItem { [weak probe] in probe?.paste() }
                    probe.scheduled?.cancel()
                    probe.scheduled = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
                }
            }
            return noErr
        }, events.count, &events, ref, &handler)
        let registration = RegisterEventHotKey(9, UInt32(controlKey | optionKey | cmdKey),
                                              EventHotKeyID(signature: 0x56485350, id: 1),
                                              GetApplicationEventTarget(), 0, &hotkey)
        report("InstallEventHandler=\(install); RegisterEventHotKey=\(registration); shortcut=⌃⌥⌘V")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        scheduled?.cancel()
        // Restore only if the test still owns the clipboard; never overwrite a newer copy.
        if ownedClipboardCount != nil { restoreClipboard() }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@main
struct ProbeMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let probe = Probe()
        app.setActivationPolicy(.regular)
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }
}
