import AppKit
import AVFoundation
import ApplicationServices
import Security

enum Permissions {

    enum InstallLocation: Equatable, Sendable {
        case applications
        case diskImage
        case translocated
        case downloads
        case other(String)

        func needsMoveToApplications(isDevelopmentBuild: Bool) -> Bool {
            switch self {
            case .applications:
                return false
            case .diskImage, .translocated:
                return true
            case .downloads, .other:
                return !isDevelopmentBuild
            }
        }
    }

    enum SignatureKind: Equatable, Sendable {
        case developerID(teamID: String?)
        case appleDevelopment(teamID: String?)
        case adhoc
        case otherSigned(authority: String?, teamID: String?)
        case unsigned

        var isDeveloperID: Bool {
            if case .developerID = self { return true }
            return false
        }

        var losesAccessibilityOnUpdate: Bool {
            switch self {
            case .adhoc, .unsigned:
                return true
            case .developerID, .appleDevelopment, .otherSigned:
                return false
            }
        }
    }

    enum AccessibilityResetOutcome: Equatable, Sendable {
        case resetAndPrompted
        case resetFailed
    }

    static var microphoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var microphoneDenied: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .denied
    }

    static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    /// Text insertion posts synthetic keystrokes, which requires Accessibility.
    static var accessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    static func openSystemSettings(_ pane: Pane) {
        let urlString: String
        switch pane {
        case .microphone:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .accessibility:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func revealCurrentAppInFinder() {
        revealInFinder(Bundle.main.bundleURL)
    }

    static func installLocation(
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> InstallLocation {
        let rawPath = bundleURL.standardizedFileURL.path
        let resolvedPath = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        if rawPath.contains("/AppTranslocation/") || resolvedPath.contains("/AppTranslocation/") {
            return .translocated
        }
        if isInsideDirectory(rawPath, "/Volumes") || isInsideDirectory(resolvedPath, "/Volumes") {
            return .diskImage
        }
        let homePath = homeDirectoryURL.standardizedFileURL.path
        let resolvedHomePath = homeDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let appDirs = ["/Applications", "/System/Applications", "\(homePath)/Applications", "\(resolvedHomePath)/Applications"]
        if appDirs.contains(where: { isInsideDirectory(rawPath, $0) || isInsideDirectory(resolvedPath, $0) }) {
            return .applications
        }
        let downloadDirs = ["\(homePath)/Downloads", "\(resolvedHomePath)/Downloads"]
        if downloadDirs.contains(where: { isInsideDirectory(rawPath, $0) || isInsideDirectory(resolvedPath, $0) }) {
            return .downloads
        }
        return .other(bundleURL.standardizedFileURL.deletingLastPathComponent().path)
    }

    static func classifySignature(flags: UInt32, teamID: String?, leafCommonName: String?) -> SignatureKind {
        if (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0 {
            return .adhoc
        }
        if let leafCommonName {
            if leafCommonName.hasPrefix("Developer ID Application:") {
                return .developerID(teamID: teamID)
            }
            if leafCommonName.hasPrefix("Apple Development:") || leafCommonName.hasPrefix("Mac Developer:") {
                return .appleDevelopment(teamID: teamID)
            }
            return .otherSigned(authority: leafCommonName, teamID: teamID)
        }
        if let teamID, !teamID.isEmpty {
            return .otherSigned(authority: nil, teamID: teamID)
        }
        return .unsigned
    }

    static func currentSignatureKind(bundleURL: URL = Bundle.main.bundleURL) -> SignatureKind {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, SecCSFlags(), &staticCode) == errSecSuccess,
              let staticCode else {
            return .unsigned
        }
        var infoRef: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoRef
        )
        guard status == errSecSuccess, let info = infoRef as? [String: Any] else {
            return .unsigned
        }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        var leafName: String?
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certs.first {
            var commonName: CFString?
            if SecCertificateCopyCommonName(leaf, &commonName) == errSecSuccess,
               let commonName {
                leafName = commonName as String
            }
        }
        return classifySignature(flags: flags, teamID: teamID, leafCommonName: leafName)
    }

    static func duplicateApplicationURLs(
        bundleID: String? = Bundle.main.bundleIdentifier,
        currentBundleURL: URL = Bundle.main.bundleURL,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        registeredURLs: ((String) -> [URL])? = nil,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [URL] {
        guard let bundleID, !bundleID.isEmpty, !AppIdentity.isDevelopment(bundleID: bundleID) else {
            return []
        }
        let lookup = registeredURLs ?? { id in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id) }
        let currentPath = currentBundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let homePath = homeDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let userTrash = "\(homePath)/.Trash"
        var seen = Set<String>()
        var duplicates: [URL] = []
        for candidate in lookup(bundleID) {
            let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
            let path = resolved.path
            guard path != currentPath,
                  path.hasSuffix(".app"),
                  !path.contains("/AppTranslocation/"),
                  !isInsideDirectory(path, "/Volumes"),
                  !path.contains("/.Trash/"),
                  !isInsideDirectory(path, userTrash),
                  fileExists(path),
                  seen.insert(path).inserted else {
                continue
            }
            duplicates.append(resolved)
        }
        return duplicates.sorted { $0.path < $1.path }
    }

    static func isValidResetBundleID(_ bundleID: String?) -> Bool {
        guard let bundleID,
              !bundleID.isEmpty,
              bundleID.contains("."),
              !bundleID.hasPrefix("-"),
              !bundleID.hasPrefix("."),
              !bundleID.hasSuffix(".") else {
            return false
        }
        return bundleID.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-" || scalar == "_"
        }
    }

    static func resetAndPromptForAccessibility(
        bundleID: String? = Bundle.main.bundleIdentifier,
        runReset: (String) -> Bool = runTCCAccessibilityReset,
        prompt: () -> Void = promptForAccessibility,
        openSettings: () -> Void = { openSystemSettings(.accessibility) }
    ) -> AccessibilityResetOutcome {
        guard isValidResetBundleID(bundleID), let bundleID else {
            openSettings()
            return .resetFailed
        }
        let resetOK = runReset(bundleID)
        prompt()
        openSettings()
        return resetOK ? .resetAndPrompted : .resetFailed
    }

    @MainActor
    static func resetAndPromptForAccessibilityAsync(
        bundleID: String? = Bundle.main.bundleIdentifier
    ) async -> AccessibilityResetOutcome {
        guard isValidResetBundleID(bundleID), let bundleID else {
            openSystemSettings(.accessibility)
            return .resetFailed
        }
        let resetOK = await Task.detached(priority: .userInitiated) {
            runTCCAccessibilityReset(bundleID: bundleID)
        }.value
        promptForAccessibility()
        openSystemSettings(.accessibility)
        return resetOK ? .resetAndPrompted : .resetFailed
    }

    /// Clears a stale or disabled Accessibility entry without showing the legacy
    /// modal prompt, then reopens the Accessibility pane for the guided drag flow.
    @MainActor
    static func resetAccessibilityForGuidedSetupAsync(
        bundleID: String? = Bundle.main.bundleIdentifier
    ) async -> Bool {
        guard isValidResetBundleID(bundleID), let bundleID else {
            openSystemSettings(.accessibility)
            return false
        }
        let resetOK = await Task.detached(priority: .userInitiated) {
            runTCCAccessibilityReset(bundleID: bundleID)
        }.value
        openSystemSettings(.accessibility)
        return resetOK
    }

    private static func runTCCAccessibilityReset(bundleID: String) -> Bool {
        guard isValidResetBundleID(bundleID) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "Accessibility", bundleID]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            log("permissions: tccutil launch failed (\(error.localizedDescription))")
            return false
        }
        if finished.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            log("permissions: tccutil timed out for \(bundleID)")
            return false
        }
        let ok = process.terminationStatus == 0
        if !ok {
            log("permissions: tccutil exited with status \(process.terminationStatus) for \(bundleID)")
        }
        return ok
    }

    private static func isInsideDirectory(_ path: String, _ directory: String) -> Bool {
        guard !directory.isEmpty else { return false }
        let cleanDir = directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        return path.hasPrefix(cleanDir + "/")
    }

    enum Pane { case microphone, accessibility }
}
