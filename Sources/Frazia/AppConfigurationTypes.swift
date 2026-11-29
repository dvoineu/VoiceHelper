import Foundation

enum FeatureFlags {
    static var appProfiles = false
    static var dictionary = false
    static var updates = true
    static var supportReport = false
}

enum InterfaceLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = ""
    case ru = "ru"
    case en = "en"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System default")
        case .ru: return "Русский"
        case .en: return "English"
        }
    }

    static func current(defaults: UserDefaults = .standard) -> Self {
        if let stored = defaults.string(forKey: "interfaceLanguage"), let value = Self(rawValue: stored) {
            return value
        }
        if let list = defaults.stringArray(forKey: "AppleLanguages"), list.count == 1,
           let first = list.first, let value = Self(rawValue: first), value != .system {
            return value
        }
        return .system
    }

    static func apply(_ language: Self, defaults: UserDefaults = .standard) {
        switch language {
        case .system:
            defaults.removeObject(forKey: "interfaceLanguage")
            defaults.removeObject(forKey: "AppleLanguages")
        case .ru, .en:
            defaults.set(language.rawValue, forKey: "interfaceLanguage")
            defaults.set([language.rawValue], forKey: "AppleLanguages")
        }
        defaults.synchronize()
    }
}

enum STTProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case local
    case openai
    case deepgram

    var id: String { rawValue }

    var label: String {
        switch self {
        case .local: return String(localized: "Local Whisper")
        case .openai: return String(localized: "OpenAI-compatible API")
        case .deepgram: return String(localized: "Deepgram (streaming)")
        }
    }

    var shortLabel: String {
        switch self {
        case .local: return String(localized: "Local Whisper")
        case .openai: return String(localized: "OpenAI API")
        case .deepgram: return "Deepgram"
        }
    }

    static var cardOrder: [STTProvider] { [.local, .openai, .deepgram] }

    var cardTitle: String {
        switch self {
        case .local: return String(localized: "On this Mac")
        case .deepgram: return "Deepgram"
        case .openai: return String(localized: "OpenAI-compatible API")
        }
    }

    var cardSubtitle: String {
        switch self {
        case .local: return String(localized: "Offline models")
        case .deepgram: return String(localized: "Streaming")
        case .openai: return String(localized: "Cloud API")
        }
    }

    var cardDetail: String {
        switch self {
        case .local: return String(localized: "Works without internet. Audio never leaves this Mac.")
        case .deepgram: return String(localized: "Recognizes while you speak. Requires an API key.")
        case .openai: return String(localized: "Transcribes after you stop. Requires an API key.")
        }
    }
}

enum KeyCheck: Equatable, Sendable {
    case idle
    case checking
    case ok(model: String, at: Date)
    case rejected(code: Int)
    case offline(host: String)
}

enum ProviderProbe {
    static func check(
        provider: STTProvider,
        key: String,
        baseURL: String = "https://api.openai.com/v1",
        model: String,
        session: URLSession = .shared,
        now: Date = Date()
    ) async -> KeyCheck {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty, provider != .local else { return .idle }

        let endpointURL: URL?
        let authValue: String
        let fallbackHost: String
        switch provider {
        case .local:
            return .idle
        case .deepgram:
            endpointURL = URL(string: "https://api.deepgram.com/v1/projects")
            authValue = "Token \(trimmedKey)"
            fallbackHost = "api.deepgram.com"
        case .openai:
            let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            endpointURL = URL(string: "\(base)/models")
            authValue = "Bearer \(trimmedKey)"
            fallbackHost = URL(string: base)?.host ?? base
        }

        guard let url = endpointURL, provider == .deepgram || isProbeableBaseURL(baseURL),
              let host = url.host, !host.isEmpty else {
            return .offline(host: fallbackHost)
        }

        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.setValue(authValue, forHTTPHeaderField: "Authorization")

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .offline(host: host)
            }
            if (200..<300).contains(http.statusCode) {
                let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
                return .ok(model: trimmedModel.isEmpty ? provider.shortLabel : trimmedModel, at: now)
            }
            return .rejected(code: http.statusCode)
        } catch {
            return .offline(host: host)
        }
    }

    /// The key goes only to a complete https address; plain http is allowed
    /// for a server on this Mac.
    static func isProbeableBaseURL(_ baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else { return false }
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        switch scheme {
        case "https":
            return isLoopback || (host.contains(".") && !host.hasSuffix(".") && !host.hasPrefix("."))
        case "http":
            return isLoopback
        default:
            return false
        }
    }
}

/// Manages debounced API key probing against OpenAI-compatible or Deepgram endpoints,
/// discarding stale results when the user edits provider, key, or base URL mid-flight.
@MainActor
final class KeyCheckController {
    struct Target: Equatable {
        let provider: STTProvider
        let key: String
        let baseURL: String
        let model: String
    }

    private var scheduledWork: Task<Void, Never>?

    func cancel() {
        scheduledWork?.cancel()
        scheduledWork = nil
    }

    func schedule(
        target: Target,
        currentTarget: @escaping @MainActor () -> Target,
        onState: @escaping @MainActor (KeyCheck) -> Void
    ) {
        cancel()
        onState(.idle)
        if target.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || target.provider == .local {
            return
        }
        // Never send the key to a half-typed server address.
        if target.provider == .openai, !ProviderProbe.isProbeableBaseURL(target.baseURL) {
            return
        }
        scheduledWork = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            await self.check(target: currentTarget(), currentTarget: currentTarget, session: .shared, onState: onState)
        }
    }

    /// Runs a probe immediately without cancelling `scheduledWork`, because the debounced
    /// check runs inside that very task.
    func check(
        target: Target,
        currentTarget: @MainActor () -> Target,
        session: URLSession = .shared,
        onState: @MainActor (KeyCheck) -> Void
    ) async {
        guard target.provider != .local,
              !target.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            onState(.idle)
            return
        }
        onState(.checking)
        let result = await ProviderProbe.check(
            provider: target.provider,
            key: target.key,
            baseURL: target.baseURL,
            model: target.model,
            session: session
        )
        let latest = currentTarget()
        if !Task.isCancelled,
           latest.provider == target.provider,
           latest.key == target.key,
           latest.baseURL == target.baseURL {
            onState(result)
        }
    }
}

struct LanguageChoice: Identifiable, Hashable {
    let code: String
    let name: String
    var id: String { code }

    static var all: [LanguageChoice] {
        [
            .init(code: "auto", name: String(localized: "Auto-detect")),
            .init(code: "ru", name: String(localized: "Russian")),
            .init(code: "en", name: String(localized: "English")),
            .init(code: "uk", name: String(localized: "Ukrainian")),
            .init(code: "de", name: String(localized: "German")),
            .init(code: "fr", name: String(localized: "French")),
            .init(code: "es", name: String(localized: "Spanish")),
            .init(code: "it", name: String(localized: "Italian")),
            .init(code: "pt", name: String(localized: "Portuguese")),
            .init(code: "pl", name: String(localized: "Polish")),
            .init(code: "tr", name: String(localized: "Turkish")),
            .init(code: "zh", name: String(localized: "Chinese")),
            .init(code: "ja", name: String(localized: "Japanese")),
            .init(code: "ko", name: String(localized: "Korean")),
            .init(code: "ar", name: String(localized: "Arabic")),
        ]
    }
}
