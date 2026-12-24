import Foundation

/// A primary speech model already downloading can take a pending recording.
/// Additional models have no pending-session queue and must be installed.
enum RecognitionReadiness: Equatable {
    case ready
    case downloading(String)
    case missingModel(String)
    case configurationRequired(String)

    var canRecord: Bool {
        switch self {
        case .ready, .downloading: return true
        case .missingModel, .configurationRequired: return false
        }
    }

    var message: String? {
        switch self {
        case .ready: return nil
        case .downloading(let id): return String(localized: "Downloading model \(id)")
        case .missingModel(let id): return String(localized: "Model \(id) is not downloaded — Download…")
        case .configurationRequired(let message): return message
        }
    }
}

extension AppState {
    /// Does not query the network, request microphone access or read the target.
    func recognitionReadiness(
        for candidate: STTProvider? = nil,
        isDownloaded: (String) -> Bool
    ) -> RecognitionReadiness {
        let engine = candidate ?? provider
        if engine == .local {
            let primary = localModelID
            let pending = downloadingProgress(for: primary) != nil
            if !pending && !isDownloaded(primary) { return .missingModel(primary) }
            if textCleanupMode != .off,
               let missing = activeLocalModelIDs.sorted().first(where: { $0 != primary && !isDownloaded($0) }) {
                return .missingModel(missing)
            }
            return pending ? .downloading(primary) : .ready
        }

        let key = engine == .openai ? openAIKey : deepgramKey
        let model = engine == .openai ? openAIModel : deepgramModel
        let keyError = engine == .openai ? openAIKeyError : deepgramKeyError
        if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .configurationRequired(TranscriptionError.missingAPIKey(engine.shortLabel).localizedDescription)
        }
        if engine == .openai, !ProviderProbe.isProbeableBaseURL(openAIBaseURL) {
            return .configurationRequired(TranscriptionError.invalidURL.localizedDescription)
        }
        // An offline probe or a missing /models endpoint does not imply rejected credentials.
        let rejected = engine == provider && (keyCheck == .rejected(code: 401) || keyCheck == .rejected(code: 403))
        if keyError != nil || rejected || model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .configurationRequired(String(localized: "Choose a downloaded model or check your API key before trying dictation."))
        }
        return .ready
    }

    /// The setup wizard also asks for a successful, explicit cloud connection test.
    func onboardingEngineReady(isDownloaded: (String) -> Bool) -> Bool {
        guard recognitionReadiness(isDownloaded: isDownloaded).canRecord else { return false }
        if provider == .local { return true }
        if case .ok = keyCheck { return true }
        return false
    }

    func recordingProblem(microphoneDenied: Bool, isDownloaded: (String) -> Bool) -> (title: String, section: SettingsTab)? {
        if microphoneDenied {
            return (String(localized: "Microphone access needed — Fix…"), .general)
        }
        let readiness = recognitionReadiness(isDownloaded: isDownloaded)
        if !readiness.canRecord, let message = readiness.message {
            return (message, .recognition)
        }
        if microphoneUnavailable {
            return (audioDevices.error ?? String(localized: "The selected microphone is unavailable. Choose an available microphone."), .microphone)
        }
        return nil
    }
}
