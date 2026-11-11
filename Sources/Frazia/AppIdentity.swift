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
        signature: Permissions.SignatureKind = Permissions.currentSignatureKind()
    ) -> Bool {
        isProduction(bundleID: bundleID) && signature.isDeveloperID
    }
}
