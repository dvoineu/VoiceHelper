import Foundation

/// A bounded, explicitly controlled PostHog queue. No SDK-owned queue is used:
/// withdrawing consent cancels the active request and removes unsent events.
@MainActor
final class AnalyticsClient {
    #if DEBUG
    static let shared = AnalyticsClient(available: false)
    #else
    static let shared = AnalyticsClient(available: AppIdentity.allowsProductionAnalytics())
    #endif
    enum InstallClass: String { case new, existing, unknown }
    enum SetupOutcome: String { case completed, skipped }
    enum SetupErrorStage: String { case microphone, accessibility, provider, model }
    enum SetupErrorCode: String {
        case permissionNotGranted = "permission_not_granted"
        case tccResetRequested = "tcc_reset_requested"
        case rejected
        case offline
        case downloadFailed = "download_failed"
    }
    enum ErrorStage: String { case recording, recognition, insertion, other }
    enum UnsuccessfulRecognition: String { case empty, failed, cancelled }
    enum Delivery: String { case verified, unverified, manual, failed, interrupted, notAttempted = "not_attempted" }
    struct Event: Codable, Sendable {
        let uuid: String
        let timestamp: String
        let name: String
        let distinctID: String
        let properties: [String: String]
    }

    nonisolated private static let token = "phc_p7Qa9Q6PK4WoNhAgPx8S6gEJf655xJoMrV6VMpzjiEGc"
    nonisolated private static let endpoint = URL(string: "https://eu.i.posthog.com/i/v0/e/")!
    private static let consentKey = "analytics.allowed"
    private static let idKey = "analytics.installationID"
    private static let queueKey = "analytics.queue"
    private static let observedKey = "analytics.firstObserved"
    private static let linkedKey = "analytics.linkRequested"
    private static let installClassKey = "analytics.installClass"
    private let defaults: UserDefaults
    private let available: Bool
    private let send: @Sendable (Event) async -> Bool
    private var worker: Task<Void, Never>?
    private var generation = 0
    private var queue: [Event]
    private let maxQueueSize = 100

    init(defaults: UserDefaults = .standard, available: Bool = true,
         send: @escaping @Sendable (Event) async -> Bool = { await AnalyticsClient.sendEvent($0) }) {
        self.defaults = defaults
        self.available = available
        self.send = send
        if available, defaults.bool(forKey: Self.consentKey), let data = defaults.data(forKey: Self.queueKey) {
            queue = (try? JSONDecoder().decode([Event].self, from: data)) ?? []
        } else {
            queue = []
            if available { defaults.removeObject(forKey: Self.queueKey) }
        }
    }

    var isAvailable: Bool { available }
    var isEnabled: Bool { available && defaults.bool(forKey: Self.consentKey) }
    var pendingCount: Int { queue.count }

    /// Capture legacy evidence before onboarding can create the same keys in a
    /// fresh installation. No identifier, event or network request is created.
    static func classifyAtLaunch(defaults: UserDefaults = .standard) {
        guard defaults.string(forKey: installClassKey) == nil else { return }
        let outcome = defaults.string(forKey: "onboarding.outcome")
        let legacy = outcome == "completed" || outcome == "skipped" || defaults.bool(forKey: "hasShownSettings")
        defaults.set((legacy ? InstallClass.existing : .unknown).rawValue, forKey: installClassKey)
    }

    static func storedInstallClass(defaults: UserDefaults = .standard) -> InstallClass {
        defaults.string(forKey: installClassKey).flatMap(InstallClass.init(rawValue:)) ?? .unknown
    }

    func enable(installClass: InstallClass) {
        guard available else { return }
        defaults.set(true, forKey: Self.consentKey)
        resume(installClass: installClass)
    }

    func resume(installClass: InstallClass) {
        guard isEnabled else { return }
        if !defaults.bool(forKey: Self.observedKey) {
            enqueue(name: "app_first_observed", properties: ["install_class": installClass.rawValue, "link_state": "unknown"])
            defaults.set(true, forKey: Self.observedKey)
        }
        startWorker()
    }

    func disable() {
        guard available else { return }
        defaults.set(false, forKey: Self.consentKey)
        generation += 1
        worker?.cancel()
        worker = nil
        queue.removeAll()
        defaults.removeObject(forKey: Self.queueKey)
        defaults.removeObject(forKey: Self.idKey)
        defaults.removeObject(forKey: Self.linkedKey)
        // A later opt-in starts a new anonymous observation with a new ID.
        defaults.removeObject(forKey: Self.observedKey)
    }

    func recordSetup(_ outcome: SetupOutcome) {
        enqueue(name: "setup_outcome", properties: ["outcome": outcome.rawValue])
    }

    func recordSetupError(stage: SetupErrorStage, code: SetupErrorCode) {
        enqueue(name: "setup_error", properties: ["stage": stage.rawValue, "error_code": code.rawValue])
    }

    @discardableResult
    func linkWebsiteVisitor(_ visitor: UUID) -> Bool {
        guard isEnabled, !defaults.bool(forKey: Self.linkedKey),
              let appID = defaults.string(forKey: Self.idKey), UUID(uuidString: appID) != nil,
              visitor.uuidString.lowercased() != appID.lowercased() else { return false }
        enqueue(name: "$identify", properties: ["$anon_distinct_id": visitor.uuidString.lowercased()])
        defaults.set(true, forKey: Self.linkedKey)
        return true
    }

    func recordDictation(trial: Bool, delivery: Delivery) {
        enqueue(name: "dictation_finished", properties: [
            "context": trial ? "trial" : "regular",
            "recognition": "success",
            "delivery": delivery.rawValue,
        ])
    }

    func recordUnsuccessfulDictation(trial: Bool, outcome: UnsuccessfulRecognition) {
        enqueue(name: "dictation_finished", properties: [
            "context": trial ? "trial" : "regular",
            "recognition": outcome.rawValue,
            "delivery": Delivery.notAttempted.rawValue,
        ])
    }

    /// The app's local failure code may contain an HTTP status or other detail.
    /// Only these fixed categories are allowed to leave the device.
    func recordDictationFailure(trial: Bool, stage: ErrorStage, code: String) {
        let category: String
        switch code {
        case "speech-empty", "speech-noSpeech", "speech-lowSignal": category = "no_speech"
        case "speech-invalid": category = "invalid_audio"
        case "timeout", "audio-timeout": category = "timeout"
        case "storage": category = "storage"
        case "resource-limit": category = "resource_limit"
        case "insertion": category = "insertion"
        case let value where value.hasPrefix("http-"): category = "service"
        default: category = "other"
        }
        enqueue(name: "dictation_error", properties: [
            "context": trial ? "trial" : "regular",
            "stage": stage.rawValue,
            "error_code": category,
        ])
    }

    private func enqueue(name: String, properties: [String: String]) {
        guard isEnabled else { return }
        let id = defaults.string(forKey: Self.idKey) ?? UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.idKey)
        let event = Event(uuid: UUID().uuidString.lowercased(),
                          timestamp: ISO8601DateFormatter().string(from: Date()),
                          name: name, distinctID: id, properties: properties)
        queue.append(event)
        if queue.count > maxQueueSize { queue.removeFirst(queue.count - maxQueueSize) }
        persist()
        startWorker()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(queue) { defaults.set(data, forKey: Self.queueKey) }
    }

    private func startWorker() {
        guard isEnabled, worker == nil, !queue.isEmpty else { return }
        let currentGeneration = generation
        worker = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.isEnabled, currentGeneration == self.generation, let event = self.queue.first {
                let delivered = await self.send(event)
                guard !Task.isCancelled, self.isEnabled, currentGeneration == self.generation else { return }
                if delivered {
                    if self.queue.first?.uuid == event.uuid { self.queue.removeFirst(); self.persist() }
                } else {
                    do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                }
            }
            if currentGeneration == self.generation { self.worker = nil }
        }
    }

    nonisolated static func payload(for event: Event) throws -> Data {
        var properties: [String: Any] = event.properties
        properties["distinct_id"] = event.distinctID
        properties["schema_version"] = 1
        properties["source"] = "app"
        properties["environment"] = "production"
        properties["$geoip_disable"] = true
        let payload: [String: Any] = ["token": token, "event": event.name, "uuid": event.uuid,
                                     "timestamp": event.timestamp, "properties": properties]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    nonisolated private static func sendEvent(_ event: Event) async -> Bool {
        guard let body = try? payload(for: event) else { return false }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 10
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch { return false }
    }
}
