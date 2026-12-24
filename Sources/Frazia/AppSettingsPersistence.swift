import Foundation
import ServiceManagement

/// Encapsulates `UserDefaults`, Keychain, login-item registration, and legacy settings
/// migration for `AppState`.
enum AppSettingsPersistence {
    static func set(_ value: Any, key: String, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: key)
    }

    static func setHotkey(_ hotkey: Hotkey?, key: String, defaults: UserDefaults = .standard) {
        if let hotkey {
            defaults.set(Int(hotkey.keyCode), forKey: key + ".code")
            defaults.set(Int(hotkey.modifiers), forKey: key + ".mods")
        } else {
            defaults.removeObject(forKey: key + ".code")
            defaults.removeObject(forKey: key + ".mods")
        }
    }

    static func saveKey(_ value: String, key: String) -> String? {
        do {
            try KeychainStore.set(value, forKey: key)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func applyLoginItem(enabled: Bool) {
        // Only meaningful when running from a real .app bundle.
        guard Bundle.main.bundleIdentifier != nil else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Not fatal (e.g. running via `swift run`).
        }
    }

    /// Clears the deprecated in-app `interfaceLanguage` override and the
    /// matching `AppleLanguages` value it wrote, while leaving any per-app
    /// language configured directly in macOS System Settings untouched.
    static func migrateLegacyInterfaceLanguage(defaults: UserDefaults = .standard) {
        guard let stored = defaults.string(forKey: "interfaceLanguage") else { return }
        defaults.removeObject(forKey: "interfaceLanguage")
        if !stored.isEmpty, defaults.stringArray(forKey: "AppleLanguages") == [stored] {
            defaults.removeObject(forKey: "AppleLanguages")
        }
    }

    @MainActor
    static func load(
        into state: AppState,
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        migrateLegacyInterfaceLanguage(defaults: defaults)
        state.settingsTab = AppState.SettingsTab.migrated(stored: defaults.string(forKey: "settingsTab"))
        if let raw = defaults.string(forKey: "provider"), let value = STTProvider(rawValue: raw) {
            state.provider = value
        }
        if let value = defaults.string(forKey: "language") { state.languageCode = value }
        if let recent = defaults.stringArray(forKey: "recentLanguageCodes"), !recent.isEmpty {
            state.recentLanguageCodes = recent.filter { $0 != "auto" }
        }
        if let raw = defaults.string(forKey: "insertMethod"), let value = TextInjector.Method(rawValue: raw) {
            state.insertMethod = value
        }
        if defaults.object(forKey: "restoreClipboard") != nil { state.restoreClipboard = defaults.bool(forKey: "restoreClipboard") }
        state.verifyInsertedText = defaults.bool(forKey: "verifyInsertedText")
        state.insertionReliability = InsertionReliability.migrated(
            stored: defaults.string(forKey: "insertionReliability"),
            legacyVerify: state.verifyInsertedText
        )
        state.playSounds = defaults.bool(forKey: "playSounds")
        if defaults.object(forKey: "submitWithModifier") != nil { state.submitWithModifier = defaults.bool(forKey: "submitWithModifier") }
        state.autoStopDelay = AutoStopDelay(rawValue: defaults.double(forKey: "autoStopAfterSilence")) ?? .off
        if defaults.object(forKey: "voiceCommands") != nil { state.voiceCommandsEnabled = defaults.bool(forKey: "voiceCommands") }
        state.overlayMode = OverlayMode.migrated(
            stored: defaults.string(forKey: "overlayMode"),
            legacyShowOverlay: defaults.object(forKey: "showOverlay") == nil ? nil : defaults.bool(forKey: "showOverlay")
        )
        if defaults.object(forKey: "launchAtLogin") != nil { state.launchAtLogin = defaults.bool(forKey: "launchAtLogin") }
        if defaults.object(forKey: "useClassicMenu") != nil { state.useClassicMenu = defaults.bool(forKey: "useClassicMenu") }
        if defaults.object(forKey: "menuBarGesturesEnabled") != nil { state.menuBarGesturesEnabled = defaults.bool(forKey: "menuBarGesturesEnabled") }
        if defaults.object(forKey: "hideDictationTextInPanel") != nil { state.hideDictationTextInPanel = defaults.bool(forKey: "hideDictationTextInPanel") }
        if let value = defaults.string(forKey: "localModelID") { state.localModelID = value }
        if defaults.object(forKey: "vadTrimSilenceEnabled") != nil { state.vadTrimSilenceEnabled = defaults.bool(forKey: "vadTrimSilenceEnabled") }
        if let raw = defaults.string(forKey: "textCleanupMode"), let value = TextCleanupMode(rawValue: raw) {
            state.textCleanupMode = value
        }
        if let value = defaults.string(forKey: "cleanupModelID") { state.cleanupModelID = value }
        if let value = defaults.string(forKey: "customWords") { state.customWords = value }
        if defaults.object(forKey: "crossCheckEnabled") != nil { state.crossCheckEnabled = defaults.bool(forKey: "crossCheckEnabled") }
        if let value = defaults.string(forKey: "secondaryLocalModelID") { state.secondaryLocalModelID = value }
        if let value = defaults.string(forKey: "openAIBaseURL") { state.openAIBaseURL = value }
        if let value = defaults.string(forKey: "openAIModel") { state.openAIModel = value }
        if let value = defaults.string(forKey: "deepgramModel") { state.deepgramModel = value }

        if defaults.object(forKey: "toggleHotkey.code") != nil {
            state.toggleHotkey = Hotkey(
                keyCode: UInt32(defaults.integer(forKey: "toggleHotkey.code")),
                modifiers: UInt32(defaults.integer(forKey: "toggleHotkey.mods"))
            )
        }
        if defaults.object(forKey: "pttHotkey.code") != nil {
            state.pushToTalkHotkey = Hotkey(
                keyCode: UInt32(defaults.integer(forKey: "pttHotkey.code")),
                modifiers: UInt32(defaults.integer(forKey: "pttHotkey.mods"))
            )
        }
        state.hotkeyMode = HotkeyMode.migrated(
            stored: defaults.string(forKey: "hotkeyMode"),
            hasPushToTalk: state.pushToTalkHotkey != nil
        )
        if defaults.bool(forKey: "pasteLastHotkey.configured") {
            state.pasteLastHotkey = defaults.object(forKey: "pasteLastHotkey.code") == nil ? nil : Hotkey(
                keyCode: UInt32(defaults.integer(forKey: "pasteLastHotkey.code")),
                modifiers: UInt32(defaults.integer(forKey: "pasteLastHotkey.mods"))
            )
        } else {
            let migrated = Hotkey.migratedPasteLast(toggle: state.toggleHotkey, pushToTalk: state.pushToTalkHotkey)
            state.applyMigratedPasteLastHotkey(migrated)
        }
        if defaults.object(forKey: "commandPaletteHotkey.code") != nil {
            state.commandPaletteHotkey = Hotkey(
                keyCode: UInt32(defaults.integer(forKey: "commandPaletteHotkey.code")),
                modifiers: UInt32(defaults.integer(forKey: "commandPaletteHotkey.mods"))
            )
        }

        state.openAIKey = KeychainStore.get("openai_api_key")
        state.deepgramKey = KeychainStore.get("deepgram_api_key")

        // Test hooks: env vars override stored keys (used by --transcribe-test).
        if let key = environment["VH_OPENAI_KEY"], !key.isEmpty {
            state.openAIKey = key
        }
        if let key = environment["VH_DEEPGRAM_KEY"], !key.isEmpty {
            state.deepgramKey = key
        }
    }
}
