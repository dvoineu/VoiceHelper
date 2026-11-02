import Foundation
import PostHog

/// Explicit event collection. No SDK is initialized until the user opts in.
@MainActor
final class AnalyticsClient {
    enum InstallClass: String { case new, existing, unknown }

    private let defaults: UserDefaults
    private let startSDK: @MainActor () -> Void
    private let captureEvent: @MainActor (String, [String: Any]) -> Void
    private let stopSDK: @MainActor () -> Void
    private let resumeSDK: @MainActor () -> Void
    private var started = false
    private let consentKey = "analytics.allowed"
    private let observedKey = "analytics.firstObserved"

    init(defaults: UserDefaults = .standard,
         startSDK: @escaping @MainActor () -> Void = AnalyticsClient.configureSDK,
         captureEvent: @escaping @MainActor (String, [String: Any]) -> Void = { PostHogSDK.shared.capture($0, properties: $1) },
         stopSDK: @escaping @MainActor () -> Void = { PostHogSDK.shared.optOut() },
         resumeSDK: @escaping @MainActor () -> Void = { PostHogSDK.shared.optIn() }) {
        self.defaults = defaults
        self.startSDK = startSDK
        self.captureEvent = captureEvent
        self.stopSDK = stopSDK
        self.resumeSDK = resumeSDK
    }

    var isEnabled: Bool { defaults.bool(forKey: consentKey) }

    func enable(installClass: InstallClass) {
        defaults.set(true, forKey: consentKey)
        startIfNeeded()
        recordFirstObserved(installClass: installClass)
    }

    func resume(installClass: InstallClass) {
        guard isEnabled else { return }
        startIfNeeded()
        recordFirstObserved(installClass: installClass)
    }

    func disable() {
        defaults.set(false, forKey: consentKey)
        if started { stopSDK() }
    }

    private func startIfNeeded() {
        if started {
            resumeSDK()
            return
        }
        startSDK()
        started = true
    }

    private func recordFirstObserved(installClass: InstallClass) {
        guard !defaults.bool(forKey: observedKey) else { return }
        captureEvent("app_first_observed", [
            "schema_version": 1,
            "source": "app",
            "environment": "production",
            "install_class": installClass.rawValue,
            "link_state": "unknown",
            "$geoip_disable": true,
        ])
        defaults.set(true, forKey: observedKey)
    }

    private static func configureSDK() {
        let config = PostHogConfig(projectToken: "phc_p7Qa9Q6PK4WoNhAgPx8S6gEJf655xJoMrV6VMpzjiEGc", host: "https://eu.i.posthog.com")
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.enableSwizzling = false
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        config.maxQueueSize = 1000
        PostHogSDK.shared.setup(config)
        PostHogSDK.shared.optIn()
    }
}
