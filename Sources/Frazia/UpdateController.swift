import AppKit
import Combine
import Darwin
import Foundation
import Security
import Sparkle

enum UpdateChannel: String, CaseIterable, Identifiable, Sendable {
    case stable
    case beta

    static let defaultsKey = "updates.channel"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stable: return String(localized: "Stable")
        case .beta: return String(localized: "Beta")
        }
    }

    var allowedSparkleChannels: Set<String> {
        switch self {
        case .stable: return []
        case .beta: return ["beta"]
        }
    }
}

enum UpdateEligibility: Equatable, Sendable {
    case enabled(feedOverride: URL?)
    case disabledDiagnostic
    case disabledDevelopmentBuild
    case disabledUnsignedBuild
    case disabledOutsideApplications

    var isEnabled: Bool {
        if case .enabled = self { return true }
        return false
    }

    var feedOverride: URL? {
        if case .enabled(let url) = self { return url }
        return nil
    }

    var disabledReason: String? {
        switch self {
        case .enabled:
            return nil
        case .disabledDiagnostic:
            return String(localized: "Updates are disabled in diagnostic mode")
        case .disabledDevelopmentBuild:
            return String(localized: "Updates are disabled in development builds")
        case .disabledUnsignedBuild:
            return String(localized: "Updates require a Developer ID–signed Frazia build")
        case .disabledOutsideApplications:
            return String(localized: "Move Frazia to Applications to enable automatic updates")
        }
    }

    static func evaluate(
        bundleID: String? = AppIdentity.currentBundleID,
        signature: Permissions.SignatureKind = Permissions.currentSignatureKind(),
        installLocation: Permissions.InstallLocation = Permissions.installLocation(),
        arguments: [String] = CommandLine.arguments
    ) -> UpdateEligibility {
        let diagnosticFlags = ["--transcribe-test", "--insert-test", "--record-test", "--list-audio-inputs"]
        if arguments.contains(where: { diagnosticFlags.contains($0) }) {
            return .disabledDiagnostic
        }
        if let index = arguments.firstIndex(of: "--sparkle-verify-feed") {
            let rawURL = index + 1 < arguments.count ? arguments[index + 1] : nil
            guard let rawURL,
                  let url = URL(string: rawURL),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(),
                  host == "127.0.0.1" || host == "localhost",
                  AppIdentity.isProduction(bundleID: bundleID),
                  signature.isDeveloperID else {
                return .disabledUnsignedBuild
            }
            return .enabled(feedOverride: url)
        }
        if AppIdentity.isDevelopment(bundleID: bundleID) {
            return .disabledDevelopmentBuild
        }
        if !AppIdentity.isProduction(bundleID: bundleID) || !signature.isDeveloperID {
            return .disabledUnsignedBuild
        }
        if installLocation.needsMoveToApplications(isDevelopmentBuild: false) {
            return .disabledOutsideApplications
        }
        return .enabled(feedOverride: nil)
    }
}

@MainActor
final class UpdateController: NSObject, ObservableObject {
    @Published private(set) var eligibility: UpdateEligibility
    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates: Bool {
        didSet {
            guard !isSyncingAutomaticallyChecks, oldValue != automaticallyChecksForUpdates else { return }
            activeUpdater?.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }
    @Published var channel: UpdateChannel {
        didSet {
            guard oldValue != channel else { return }
            if !isEphemeralChannel {
                defaults.set(channel.rawValue, forKey: UpdateChannel.defaultsKey)
            }
            activeUpdater?.resetUpdateCycle()
        }
    }
    @Published private(set) var availableUpdateVersion: String?
    @Published private(set) var isInstallDeferredForDictation = false
    @Published private(set) var lastUpdateError: String?

    private let state: AppState
    private let defaults: UserDefaults
    private let isEphemeralChannel: Bool
    private let shouldRelaunch: Bool
    private let postponeThenNoRelaunch: Bool
    private var didObservePostponeHook = false
    private var isSyncingAutomaticallyChecks = false
    private var updater: SPUUpdater?
    private var standardDriver: SPUStandardUserDriver?
    private var verifyingDriver: SignatureVerifyingUserDriver?
    private var e2eDriver: HeadlessE2EDriver?
    private var canCheckObservation: NSKeyValueObservation?
    private var phaseObservation: AnyCancellable?
    private var deferredInstallHandler: (() -> Void)?
    private var deferredInstallTask: Task<Void, Never>?

    private var activeUpdater: SPUUpdater? { updater }

    init(
        state: AppState,
        defaults: UserDefaults = .standard,
        eligibility: UpdateEligibility? = nil,
        startSparkle: Bool? = nil,
        arguments: [String] = CommandLine.arguments
    ) {
        let resolvedEligibility = eligibility ?? UpdateEligibility.evaluate(arguments: arguments)
        let e2eChannel = Self.argumentValue("--sparkle-e2e-channel", in: arguments).flatMap(UpdateChannel.init(rawValue:))
        let storedChannel = defaults.string(forKey: UpdateChannel.defaultsKey).flatMap(UpdateChannel.init(rawValue:))
        let initialChannel = e2eChannel ?? storedChannel ?? .stable
        let initialAutoCheck: Bool
        if defaults.object(forKey: "SUEnableAutomaticChecks") != nil {
            initialAutoCheck = defaults.bool(forKey: "SUEnableAutomaticChecks")
        } else {
            initialAutoCheck = resolvedEligibility.isEnabled
        }

        self.state = state
        self.defaults = defaults
        self.isEphemeralChannel = e2eChannel != nil
        self.shouldRelaunch = !arguments.contains("--sparkle-e2e-no-relaunch")
        self.postponeThenNoRelaunch = arguments.contains("--sparkle-e2e-postpone-then-no-relaunch")
        self.eligibility = resolvedEligibility
        self.channel = initialChannel
        self.automaticallyChecksForUpdates = initialAutoCheck
        super.init()

        phaseObservation = state.$phase
            .sink { [weak self] newPhase in
                guard let self, self.deferredInstallHandler != nil else { return }
                self.deferredInstallTask?.cancel()
                guard newPhase == .idle else { return }
                self.deferredInstallTask = Task { @MainActor [weak self] in
                    guard !Task.isCancelled else { return }
                    // Esc queues draft removal before publishing idle. Reading
                    // the serial store waits for that work without blocking UI.
                    await self?.state.dictations.refresh()
                    guard !Task.isCancelled else { return }
                    self?.flushDeferredInstallIfReady()
                }
            }

        let shouldStart = startSparkle ?? (state === AppState.shared && resolvedEligibility.isEnabled)
        guard shouldStart, resolvedEligibility.isEnabled else { return }

        if let reportPath = Self.argumentValue("--sparkle-e2e-report", in: arguments),
           resolvedEligibility.feedOverride != nil {
            startHeadlessE2E(reportPath: reportPath, arguments: arguments)
        } else {
            let innerDriver = SPUStandardUserDriver(hostBundle: .main, delegate: self)
            standardDriver = innerDriver
            let gateDriver = SignatureVerifyingUserDriver(
                inner: innerDriver,
                onValidationFailure: { [weak self] error in
                    self?.handleUpdateAbort(error: error)
                }
            )
            verifyingDriver = gateDriver
            let spuUpdater = SPUUpdater(
                hostBundle: .main,
                applicationBundle: .main,
                userDriver: gateDriver,
                delegate: self
            )
            updater = spuUpdater
            observeCanCheck(spuUpdater)
            do {
                try spuUpdater.start()
                syncAutomaticallyChecks(from: spuUpdater)
            } catch {
                let nsError = error as NSError
                log("updates: failed to start updater (\(nsError.localizedDescription))")
                lastUpdateError = nsError.localizedDescription
            }
        }
    }

    func checkForUpdates() {
        guard eligibility.isEnabled, state.phase == .idle else { return }
        lastUpdateError = nil
        if e2eDriver == nil {
            NSApp.activate(ignoringOtherApps: true)
        }
        updater?.checkForUpdates()
    }

    /// Postpones Sparkle relaunch while dictation is active so audio capture,
    /// transcription, and insertion never lose a session mid-flight.
    @discardableResult
    func handleRelaunchRequest(installHandler: @escaping () -> Void) -> Bool {
        guard state.phase != .idle else {
            return false
        }
        deferredInstallHandler = installHandler
        isInstallDeferredForDictation = true
        log("updates: postponing relaunch while dictation is active")
        return true
    }

    func handleBackgroundUpdateFound(version: String) {
        availableUpdateVersion = version
    }

    func clearAvailableUpdate() {
        availableUpdateVersion = nil
    }

    func handleUpdateAbort(error: NSError) {
        deferredInstallTask?.cancel()
        deferredInstallTask = nil
        isInstallDeferredForDictation = false
        deferredInstallHandler = nil
        if error.domain == SUSparkleErrorDomain {
            let code = OSStatus(error.code)
            if code == SUError.noUpdateError.rawValue || code == SUError.installationCanceledError.rawValue {
                return
            }
        }
        lastUpdateError = error.localizedDescription
    }

    private func flushDeferredInstallIfReady() {
        guard state.phase == .idle, let handler = deferredInstallHandler else { return }
        deferredInstallTask = nil
        deferredInstallHandler = nil
        isInstallDeferredForDictation = false
        log("updates: resuming deferred relaunch after dictation finished")
        handler()
    }

    private func observeCanCheck(_ updater: SPUUpdater) {
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] observed, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.canCheckForUpdates = observed.canCheckForUpdates
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.canCheckForUpdates = self?.activeUpdater?.canCheckForUpdates ?? false
                }
            }
        }
    }

    private func syncAutomaticallyChecks(from updater: SPUUpdater) {
        isSyncingAutomaticallyChecks = true
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        isSyncingAutomaticallyChecks = false
    }

    private static func argumentValue(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

// MARK: - SPUUpdaterDelegate

extension UpdateController: SPUUpdaterDelegate {
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        channel.allowedSparkleChannels
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        eligibility.feedOverride?.absoluteString
    }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        false
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        verifyingDriver?.candidateBuild = item.versionString
    }

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        false
    }

    func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        didObservePostponeHook = true
        e2eDriver?.recordPostponed(state.phase != .idle)
        return handleRelaunchRequest(installHandler: installHandler)
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        if postponeThenNoRelaunch && didObservePostponeHook {
            return false
        }
        return shouldRelaunch
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        e2eDriver?.recordWillRelaunch()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let nsError = error as NSError
        log("updates: aborted (\(nsError.domain) \(nsError.code): \(nsError.localizedDescription))")
        handleUpdateAbort(error: nsError)
        e2eDriver?.recordAbort(error: nsError)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        e2eDriver?.finishCycle(error: error as NSError?)
    }
}

// MARK: - SPUStandardUserDriverDelegate

extension UpdateController: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        state.phase == .idle && NSApp.isActive
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state updateState: SPUUserUpdateState
    ) {
        if handleShowingUpdate {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            handleBackgroundUpdateFound(version: update.displayVersionString)
        }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        clearAvailableUpdate()
    }

    func standardUserDriverWillFinishUpdateSession() {
        clearAvailableUpdate()
    }
}

// MARK: - Bundle Code Signature Validator & Pre-Swap Gate

enum BundleCodeSignatureValidator {
    enum ValidationError: LocalizedError, Equatable, Sendable {
        case hostNotDeveloperID
        case missingHostCode
        case missingHostDesignatedRequirement
        case missingHostIdentifier
        case invalidCandidateCode
        case designatedRequirementFailed(OSStatus)
        case signatureMismatch
        case bundleIdentifierMismatch
        case missingSparkleFramework
        case stagedBundleNotFound

        var errorDescription: String? {
            switch self {
            case .hostNotDeveloperID:
                return "Host application is not signed with Developer ID"
            case .missingHostCode:
                return "Could not inspect host application code signature"
            case .missingHostDesignatedRequirement:
                return "Host application lacks a Designated Requirement"
            case .missingHostIdentifier:
                return "Host application lacks a bundle identifier"
            case .invalidCandidateCode:
                return "Candidate update bundle cannot be opened for signature validation"
            case .designatedRequirementFailed(let status):
                return "Candidate update failed Designated Requirement check (OSStatus \(status))"
            case .signatureMismatch:
                return "Candidate update Developer ID Team ID does not match host"
            case .bundleIdentifierMismatch:
                return "Candidate update bundle identifier does not match host"
            case .missingSparkleFramework:
                return "Candidate update lacks embedded Sparkle.framework"
            case .stagedBundleNotFound:
                return "Staged candidate bundle could not be located for pre-install verification"
            }
        }
    }

    static func validateCandidateBundle(
        at candidateURL: URL,
        matchingHost hostBundleURL: URL = Bundle.main.bundleURL
    ) throws {
        let hostSignature = Permissions.currentSignatureKind(bundleURL: hostBundleURL)
        guard case .developerID(let hostTeamID) = hostSignature,
              let hostTeamID,
              !hostTeamID.isEmpty else {
            throw ValidationError.hostNotDeveloperID
        }
        guard let hostBundleID = Bundle(url: hostBundleURL)?.bundleIdentifier, !hostBundleID.isEmpty else {
            throw ValidationError.missingHostIdentifier
        }

        var hostCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(hostBundleURL as CFURL, SecCSFlags(), &hostCode) == errSecSuccess,
              let hostCode else {
            throw ValidationError.missingHostCode
        }
        var hostRequirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(hostCode, SecCSFlags(), &hostRequirement) == errSecSuccess,
              let hostRequirement else {
            throw ValidationError.missingHostDesignatedRequirement
        }

        var candidateCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidateURL as CFURL, SecCSFlags(), &candidateCode) == errSecSuccess,
              let candidateCode else {
            throw ValidationError.invalidCandidateCode
        }
        let checkFlags = SecCSFlags(
            rawValue: UInt32(kSecCSStrictValidate) | UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSCheckNestedCode)
        )
        var cfError: Unmanaged<CFError>?
        let validityStatus = SecStaticCodeCheckValidityWithErrors(candidateCode, checkFlags, hostRequirement, &cfError)
        cfError?.release()
        guard validityStatus == errSecSuccess else {
            throw ValidationError.designatedRequirementFailed(validityStatus)
        }

        let candidateSignature = Permissions.currentSignatureKind(bundleURL: candidateURL)
        guard candidateSignature == .developerID(teamID: hostTeamID) else {
            throw ValidationError.signatureMismatch
        }
        guard bundleInfo(at: candidateURL)?.bundleID == hostBundleID else {
            throw ValidationError.bundleIdentifierMismatch
        }
        var isDir: ObjCBool = false
        let sparklePath = candidateURL.appendingPathComponent("Contents/Frameworks/Sparkle.framework").path
        guard FileManager.default.fileExists(atPath: sparklePath, isDirectory: &isDir), isDir.boolValue else {
            throw ValidationError.missingSparkleFramework
        }
    }

    static func locateStagedCandidateBundle(
        bundleIdentifier: String,
        expectedBuild: String,
        excluding hostBundleURL: URL = Bundle.main.bundleURL,
        searchRoots: [URL]? = nil
    ) -> URL? {
        let excludedPath = hostBundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let fm = FileManager.default
        let roots: [URL]
        if let searchRoots {
            roots = searchRoots
        } else {
            var list: [URL] = []
            if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
                list.append(
                    caches
                        .appendingPathComponent(bundleIdentifier, isDirectory: true)
                        .appendingPathComponent("org.sparkle-project.Sparkle", isDirectory: true)
                )
            }
            list.append(URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
            list.append(hostBundleURL.deletingLastPathComponent())
            roots = list
        }

        var matches: [(url: URL, modified: Date)] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .creationDateKey]
        for root in roots where fm.fileExists(atPath: root.path) {
            let rootDepth = root.standardizedFileURL.pathComponents.count
            let isTempRoot = root.standardizedFileURL.path == URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path
            let isHostParent = root.standardizedFileURL.path == hostBundleURL.deletingLastPathComponent().standardizedFileURL.path
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsPackageDescendants]
            ) else { continue }

            for case let url as URL in enumerator {
                let standardized = url.standardizedFileURL
                let depth = standardized.pathComponents.count - rootDepth
                if depth > 4 {
                    enumerator.skipDescendants()
                    continue
                }
                if (isTempRoot || isHostParent), depth == 1, url.pathExtension != "app" {
                    let name = url.lastPathComponent
                    if !name.hasPrefix("NSIRD_") && !name.hasPrefix(".TemporaryItems") && !name.contains("Sparkle") {
                        enumerator.skipDescendants()
                        continue
                    }
                }
                guard url.pathExtension == "app" else { continue }
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path != excludedPath else { continue }
                if let info = bundleInfo(at: url),
                   info.bundleID == bundleIdentifier,
                   info.build == expectedBuild {
                    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                    let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
                    matches.append((url: url, modified: date))
                }
            }
        }
        return matches.sorted { $0.modified > $1.modified }.first?.url
    }

    private static func bundleInfo(at appURL: URL) -> (bundleID: String, build: String)? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = dict["CFBundleIdentifier"] as? String,
              let build = dict["CFBundleVersion"] as? String else {
            return nil
        }
        return (bundleID, build)
    }
}

@MainActor
private final class SignatureVerifyingUserDriver: NSObject, SPUUserDriver {
    private let inner: SPUUserDriver
    private let hostBundle: Bundle
    private let onValidationFailure: (NSError) -> Void
    var candidateBuild: String?
    private var suppressedValidationError: NSError?

    init(
        inner: SPUUserDriver,
        hostBundle: Bundle = .main,
        onValidationFailure: @escaping (NSError) -> Void
    ) {
        self.inner = inner
        self.hostBundle = hostBundle
        self.onValidationFailure = onValidationFailure
        super.init()
    }

    private func verifyStagedCandidate() -> NSError? {
        guard let bundleID = hostBundle.bundleIdentifier,
              let expectedBuild = candidateBuild else {
            let reason = BundleCodeSignatureValidator.ValidationError.stagedBundleNotFound
            log("updates: rejecting staged update (\(reason.localizedDescription))")
            return validationNSError()
        }
        guard let stagedURL = BundleCodeSignatureValidator.locateStagedCandidateBundle(
            bundleIdentifier: bundleID,
            expectedBuild: expectedBuild,
            excluding: hostBundle.bundleURL
        ) else {
            log("updates: rejecting update because staged bundle for \(bundleID) (\(expectedBuild)) was not found")
            return validationNSError()
        }
        do {
            try BundleCodeSignatureValidator.validateCandidateBundle(at: stagedURL, matchingHost: hostBundle.bundleURL)
            log("updates: verified Developer ID and Designated Requirement for staged bundle \(stagedURL.lastPathComponent)")
            return nil
        } catch {
            log("updates: rejecting staged bundle at \(stagedURL.path) (\(error.localizedDescription))")
            return validationNSError()
        }
    }

    private func validationNSError() -> NSError {
        NSError(
            domain: SUSparkleErrorDomain,
            code: Int(SUError.validationError.rawValue),
            userInfo: [
                NSLocalizedDescriptionKey: String(
                    localized: "The update failed code signature verification and was not installed."
                )
            ]
        )
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        inner.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        inner.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        candidateBuild = appcastItem.versionString
        if state.stage == .installing, let error = verifyStagedCandidate() {
            suppressedValidationError = error
            onValidationFailure(error)
            reply(.skip)
            return
        }
        inner.showUpdateFound(with: appcastItem, state: state, reply: reply)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        inner.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        inner.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        inner.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        inner.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        inner.showDownloadInitiated(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        inner.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        inner.showDownloadDidReceiveData(ofLength: length)
    }

    func showDownloadDidStartExtractingUpdate() {
        inner.showDownloadDidStartExtractingUpdate()
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        inner.showExtractionReceivedProgress(progress)
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let error = verifyStagedCandidate() {
            suppressedValidationError = error
            onValidationFailure(error)
            reply(.skip)
            return
        }
        inner.showReady(toInstallAndRelaunch: reply)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        inner.showInstallingUpdate(
            withApplicationTerminated: applicationTerminated,
            retryTerminatingApplication: retryTerminatingApplication
        )
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        inner.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func dismissUpdateInstallation() {
        inner.dismissUpdateInstallation()
        if let error = suppressedValidationError {
            suppressedValidationError = nil
            inner.showUpdaterError(error) {}
        }
    }

    func showUpdateInFocus() {
        inner.showUpdateInFocus?()
    }
}

// MARK: - Headless E2E Verification Driver

private extension UpdateController {
    func startHeadlessE2E(reportPath: String, arguments: [String]) {
        let actionRaw = Self.argumentValue("--sparkle-e2e-action", in: arguments) ?? "install"
        let action = HeadlessE2EDriver.Action(rawValue: actionRaw) ?? .install
        let recordingMs = Self.argumentValue("--sparkle-simulate-active-recording-ms", in: arguments)
            .flatMap(Int.init) ?? 0
        let readOnlyBeforeSwap = arguments.contains("--sparkle-e2e-readonly-before-swap")
        let driver = HeadlessE2EDriver(
            reportURL: URL(fileURLWithPath: reportPath),
            action: action,
            readOnlyBeforeSwap: readOnlyBeforeSwap
        )
        e2eDriver = driver
        let gateDriver = SignatureVerifyingUserDriver(
            inner: driver,
            onValidationFailure: { [weak self] error in
                self?.handleUpdateAbort(error: error)
                self?.e2eDriver?.recordAbort(error: error)
            }
        )
        verifyingDriver = gateDriver

        let spuUpdater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: gateDriver,
            delegate: self
        )
        updater = spuUpdater
        observeCanCheck(spuUpdater)

        do {
            try spuUpdater.start()
        } catch {
            let nsError = error as NSError
            driver.recordAbort(error: nsError)
            driver.finishCycle(error: nsError)
            return
        }
        syncAutomaticallyChecks(from: spuUpdater)

        if recordingMs > 0 {
            state.phase = .recording
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(recordingMs)) { [weak self] in
                self?.state.phase = .idle
            }
        }

        spuUpdater.checkForUpdates()
    }
}

@MainActor
private final class HeadlessE2EDriver: NSObject, SPUUserDriver {
    enum Action: String {
        case install
        case cancel
        case checkOnly = "check-only"
    }

    private struct Report: Codable {
        var currentVersion: String?
        var currentBuild: String?
        var foundVersion: String?
        var foundBuild: String?
        var foundChannel: String?
        var downloadedBytes: UInt64 = 0
        var postponedForDictation = false
        var willRelaunch = false
        var installed = false
        var cancelled = false
        var notFoundReason: Int?
        var errorDomain: String?
        var errorCode: Int?
        var errorDescription: String?
        var completed = false
    }

    private let reportURL: URL
    private let action: Action
    private let readOnlyBeforeSwap: Bool
    private var report: Report
    private var downloadCancellation: (() -> Void)?
    private var didCancelDownload = false
    private var finished = false

    init(reportURL: URL, action: Action, readOnlyBeforeSwap: Bool) {
        self.reportURL = reportURL
        self.action = action
        self.readOnlyBeforeSwap = readOnlyBeforeSwap
        self.report = Report(
            currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            currentBuild: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
        super.init()
        persist()
    }

    func recordPostponed(_ postponed: Bool) {
        if postponed { report.postponedForDictation = true }
        persist()
    }

    func recordWillRelaunch() {
        report.willRelaunch = true
        report.completed = true
        persist()
    }

    func recordAbort(error: NSError) {
        report.errorDomain = error.domain
        report.errorCode = error.code
        report.errorDescription = error.localizedDescription
        if let reason = error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber {
            report.notFoundReason = reason.intValue
        }
        persist()
    }

    func finishCycle(error: NSError?) {
        guard !finished else { return }
        finished = true
        if let error, report.errorCode == nil {
            recordAbort(error: error)
        }
        report.completed = true
        persist()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(report) {
            try? data.write(to: reportURL, options: .atomic)
        }
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(
        with appcastItem: SUAppcastItem,
        state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        report.foundVersion = appcastItem.displayVersionString
        report.foundBuild = appcastItem.versionString
        report.foundChannel = appcastItem.channel
        persist()
        switch action {
        case .checkOnly:
            reply(.dismiss)
        case .install, .cancel:
            reply(.install)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        recordAbort(error: error as NSError)
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        recordAbort(error: error as NSError)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        downloadCancellation = cancellation
        if action == .cancel && !didCancelDownload {
            didCancelDownload = true
            report.cancelled = true
            persist()
            DispatchQueue.main.async { cancellation() }
        }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        report.downloadedBytes += length
        if action == .cancel && !didCancelDownload, let cancellation = downloadCancellation {
            didCancelDownload = true
            report.cancelled = true
            persist()
            DispatchQueue.main.async { cancellation() }
        }
    }

    func showDownloadDidStartExtractingUpdate() {}

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if readOnlyBeforeSwap {
            let parentPath = Bundle.main.bundleURL.deletingLastPathComponent().path
            _ = chmod(parentPath, 0o555)
        }
        persist()
        reply(action == .install ? .install : .dismiss)
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {
        persist()
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        report.installed = true
        report.completed = true
        persist()
        acknowledgement()
    }

    func dismissUpdateInstallation() {
        persist()
    }
}
