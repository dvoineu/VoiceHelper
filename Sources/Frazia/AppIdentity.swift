import Foundation

enum AppIdentity {
    static let productionBundleID = "dev.voicehelper.VoiceHelper"
    static let developmentBundleID = "dev.voicehelper.VoiceHelper.dev"

    static var currentBundleID: String? {
        Bundle.main.bundleIdentifier
    }

    static func isDevelopment(bundleID: String? = currentBundleID) -> Bool {
        bundleID == developmentBundleID
    }

    static func isProduction(bundleID: String? = currentBundleID) -> Bool {
        bundleID == productionBundleID
    }

    static func keychainService(bundleID: String? = currentBundleID) -> String {
        isDevelopment(bundleID: bundleID) ? developmentBundleID : productionBundleID
    }

    static func dictationsSubpath(bundleID: String? = currentBundleID) -> String {
        isDevelopment(bundleID: bundleID) ? "VoiceHelper-Dev/Dictations" : "VoiceHelper/Dictations"
    }

    static func urlScheme(bundleID: String? = currentBundleID) -> String {
        isDevelopment(bundleID: bundleID) ? "frazia-dev" : "frazia"
    }

    static func allowsProductionAnalytics(
        bundleID: String? = currentBundleID,
        signature: Permissions.SignatureKind = Permissions.currentSignatureKind(),
        arguments: [String] = CommandLine.arguments,
        feedURL: String? = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
    ) -> Bool {
        let diagnosticFlags = [
            "--transcribe-test", "--insert-test", "--record-test", "--list-audio-inputs",
            "--onboarding", "--settings", "--sparkle-verify-feed", "--sparkle-e2e-report",
        ]
        let allowedFeed = feedURL == nil || feedURL?.hasPrefix("https://dvoineu.github.io/") == true
        return isProduction(bundleID: bundleID) && signature.isDeveloperID && allowedFeed &&
            !arguments.contains(where: { diagnosticFlags.contains($0) })
    }
}
