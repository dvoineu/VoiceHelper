import Foundation

extension AppState {
    /// Model IDs currently required by the active local configuration.
    var activeLocalModelIDs: Set<String> {
        var ids: Set<String> = []
        if !localModelID.isEmpty { ids.insert(localModelID) }
        if textCleanupMode != .off {
            if !cleanupModelID.isEmpty { ids.insert(cleanupModelID) }
            if crossCheckEnabled, !secondaryLocalModelID.isEmpty {
                ids.insert(secondaryLocalModelID)
            }
        }
        return ids
    }

    func activeLocalPreset(
        hardware: MacHardware = .current,
        isDownloaded: ((String) -> Bool)? = nil
    ) -> LocalRecognitionPreset? {
        let check: (String) -> Bool = isDownloaded ?? { ModelStore.shared.isDownloaded($0) }
        return LocalRecognitionPreset.matching(
            provider: provider,
            localModelID: localModelID,
            secondaryLocalModelID: secondaryLocalModelID,
            cleanupModelID: cleanupModelID,
            cleanupMode: textCleanupMode,
            crossCheckEnabled: crossCheckEnabled,
            vadTrimSilenceEnabled: vadTrimSilenceEnabled,
            hardware: hardware,
            isDownloaded: check
        )
    }

    func applyLocalPreset(
        _ preset: LocalRecognitionPreset,
        hardware: MacHardware = .current,
        isDownloaded: ((String) -> Bool)? = nil
    ) {
        let check: (String) -> Bool = isDownloaded ?? { ModelStore.shared.isDownloaded($0) }
        let spec = preset.resolve(hardware: hardware, isDownloaded: check)
        guard spec.isSupported else { return }
        provider = .local
        localModelID = spec.primaryModelID
        if !spec.cleanupModelID.isEmpty {
            cleanupModelID = spec.cleanupModelID
        }
        textCleanupMode = spec.cleanupMode
        crossCheckEnabled = spec.crossCheckEnabled
        secondaryLocalModelID = spec.secondaryModelID
        vadTrimSilenceEnabled = spec.vadTrimSilenceEnabled
    }

    func downloadMissingModelFromHUD(
        _ modelID: String,
        store: ModelStore? = nil,
        hardware: MacHardware = .current
    ) {
        let models = store ?? ModelStore.shared
        dismissHUD()
        if let preset = activeLocalPreset(hardware: hardware, isDownloaded: { models.isDownloaded($0) }) {
            let spec = preset.resolve(hardware: hardware, isDownloaded: { models.isDownloaded($0) })
            if spec.isSupported, spec.missingModelIDs.contains(modelID) {
                models.downloadPreset(preset, modelIDs: spec.missingModelIDs) { [weak self] in
                    self?.applyLocalPreset(preset, hardware: hardware, isDownloaded: { models.isDownloaded($0) })
                }
                openSettings(tab: .recognition)
                return
            }
        }
        if let model = models.model(for: modelID) {
            models.download(model)
        }
        openSettings(tab: .recognition)
    }

    // MARK: - Presentation & HUD Helpers

    nonisolated static func announcement(phase: Phase, result: HUDResult) -> String {
        if result != .none { return result.message }
        switch phase {
        case .recording: return String(localized: "Recording")
        case .transcribing: return String(localized: "Recognizing")
        case .inserting, .idle: return ""
        }
    }

    /// Names the microphone at the start of a recording only when it is not
    /// the obvious one: Auto skipped a virtual default, the input is virtual
    /// or external, or it changed since the last dictation.
    nonisolated static func microphoneNotice(input: AudioInputDevice, previous: AudioInputDevice?, substituted: Bool) -> String? {
        if substituted { return String(localized: "Mic: \(input.name) (virtual default skipped)") }
        let changed = previous.map { $0.uid != input.uid } ?? false
        let external = input.transport != nil && !input.isBuiltIn
        guard input.isVirtual || external || changed else { return nil }
        return String(localized: "Mic: \(input.displayName)")
    }

    /// Added to "no speech" failures so a silent virtual input is easy to spot.
    nonisolated static func inputHint(_ input: AudioInputDevice?) -> String? {
        guard let input else { return nil }
        guard input.isVirtual else { return String(localized: "Input: \(input.name).") }
        return String(localized: "Input: \(input.name). This looks like a virtual device; choose a microphone in the menu bar → Microphone.")
    }

    nonisolated static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    var isHUDVisible: Bool {
        phase != .idle || hudResult != .none
    }

    var languageName: String {
        LanguageChoice.all.first { $0.code == languageCode }?.name ?? languageCode
    }
}
