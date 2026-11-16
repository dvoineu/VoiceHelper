import Security
import XCTest
@testable import Frazia

final class PermissionsTests: XCTestCase {
    func testAppIdentityIsolatesDevelopmentFromProduction() {
        XCTAssertTrue(AppIdentity.isProduction(bundleID: "dev.voicehelper.VoiceHelper"))
        XCTAssertFalse(AppIdentity.isDevelopment(bundleID: "dev.voicehelper.VoiceHelper"))
        XCTAssertEqual(AppIdentity.keychainService(bundleID: "dev.voicehelper.VoiceHelper"), "dev.voicehelper.VoiceHelper")
        XCTAssertEqual(AppIdentity.dictationsSubpath(bundleID: "dev.voicehelper.VoiceHelper"), "VoiceHelper/Dictations")
        XCTAssertEqual(AppIdentity.urlScheme(bundleID: "dev.voicehelper.VoiceHelper"), "frazia")

        XCTAssertTrue(AppIdentity.isDevelopment(bundleID: "dev.voicehelper.VoiceHelper.dev"))
        XCTAssertFalse(AppIdentity.isProduction(bundleID: "dev.voicehelper.VoiceHelper.dev"))
        XCTAssertEqual(AppIdentity.keychainService(bundleID: "dev.voicehelper.VoiceHelper.dev"), "dev.voicehelper.VoiceHelper.dev")
        XCTAssertEqual(AppIdentity.dictationsSubpath(bundleID: "dev.voicehelper.VoiceHelper.dev"), "VoiceHelper-Dev/Dictations")
        XCTAssertEqual(AppIdentity.urlScheme(bundleID: "dev.voicehelper.VoiceHelper.dev"), "frazia-dev")

        XCTAssertTrue(AppIdentity.allowsProductionAnalytics(
            bundleID: "dev.voicehelper.VoiceHelper",
            signature: .developerID(teamID: "5W9K96U25G")
        ))
        XCTAssertFalse(AppIdentity.allowsProductionAnalytics(
            bundleID: "dev.voicehelper.VoiceHelper",
            signature: .adhoc
        ))
        XCTAssertFalse(AppIdentity.allowsProductionAnalytics(
            bundleID: "dev.voicehelper.VoiceHelper",
            signature: .appleDevelopment(teamID: "XTKCL45GU7")
        ))
        XCTAssertFalse(AppIdentity.allowsProductionAnalytics(
            bundleID: "dev.voicehelper.VoiceHelper.dev",
            signature: .developerID(teamID: "5W9K96U25G")
        ))
        XCTAssertFalse(AppIdentity.allowsProductionAnalytics(
            bundleID: nil,
            signature: .developerID(teamID: "5W9K96U25G")
        ))
    }

    func testDiagnosticLaunchesCannotSendProductionAnalytics() {
        for flag in ["--transcribe-test", "--insert-test", "--record-test", "--list-audio-inputs", "--onboarding", "--settings"] {
            XCTAssertFalse(AppIdentity.allowsProductionAnalytics(
                bundleID: AppIdentity.productionBundleID,
                signature: .developerID(teamID: "5W9K96U25G"),
                arguments: ["Frazia", flag]
            ), flag)
        }
    }

    func testInstallLocationClassifiesApplicationsDiskImageTranslocationAndBuildDir() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)

        let systemApps = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/Applications/Frazia.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(systemApps, .applications)
        XCTAssertFalse(systemApps.needsMoveToApplications(isDevelopmentBuild: false))

        let userApps = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/Users/tester/Applications/Frazia.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(userApps, .applications)

        let fakeApps = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/ApplicationsFake/Frazia.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(fakeApps, .other("/ApplicationsFake"))
        XCTAssertTrue(fakeApps.needsMoveToApplications(isDevelopmentBuild: false))

        let dmg = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/Volumes/Frazia/Frazia.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(dmg, .diskImage)
        XCTAssertTrue(dmg.needsMoveToApplications(isDevelopmentBuild: false))
        XCTAssertTrue(dmg.needsMoveToApplications(isDevelopmentBuild: true))

        let translocated = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/private/var/folders/ab/cd/T/AppTranslocation/UUID/d/Frazia.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(translocated, .translocated)
        XCTAssertTrue(translocated.needsMoveToApplications(isDevelopmentBuild: false))

        let downloads = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/Users/tester/Downloads/Frazia.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(downloads, .downloads)
        XCTAssertTrue(downloads.needsMoveToApplications(isDevelopmentBuild: false))
        XCTAssertFalse(downloads.needsMoveToApplications(isDevelopmentBuild: true))

        let buildDir = Permissions.installLocation(
            bundleURL: URL(fileURLWithPath: "/Users/tester/VoiceHelper/build/Frazia Dev.app"),
            homeDirectoryURL: home
        )
        XCTAssertEqual(buildDir, .other("/Users/tester/VoiceHelper/build"))
        XCTAssertTrue(buildDir.needsMoveToApplications(isDevelopmentBuild: false))
        XCTAssertFalse(buildDir.needsMoveToApplications(isDevelopmentBuild: true))
    }

    func testSignatureClassificationRecognizesDeveloperIDDevelopmentAdhocAndUnsigned() {
        let devID = Permissions.classifySignature(
            flags: 0x10000,
            teamID: "5W9K96U25G",
            leafCommonName: "Developer ID Application: Fixture (5W9K96U25G)"
        )
        XCTAssertEqual(devID, .developerID(teamID: "5W9K96U25G"))
        XCTAssertTrue(devID.isDeveloperID)
        XCTAssertFalse(devID.losesAccessibilityOnUpdate)

        let appleDev = Permissions.classifySignature(
            flags: 0,
            teamID: "XTKCL45GU7",
            leafCommonName: "Apple Development: Fixture (XTKCL45GU7)"
        )
        XCTAssertEqual(appleDev, .appleDevelopment(teamID: "XTKCL45GU7"))
        XCTAssertFalse(appleDev.isDeveloperID)
        XCTAssertFalse(appleDev.losesAccessibilityOnUpdate)

        let adhoc = Permissions.classifySignature(
            flags: SecCodeSignatureFlags.adhoc.rawValue,
            teamID: nil,
            leafCommonName: nil
        )
        XCTAssertEqual(adhoc, .adhoc)
        XCTAssertFalse(adhoc.isDeveloperID)
        XCTAssertTrue(adhoc.losesAccessibilityOnUpdate)

        let unsigned = Permissions.classifySignature(flags: 0, teamID: nil, leafCommonName: nil)
        XCTAssertEqual(unsigned, .unsigned)
        XCTAssertTrue(unsigned.losesAccessibilityOnUpdate)
    }

    func testDuplicateApplicationDetectionExcludesCurrentMountedTranslocatedAndTrashCopies() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let current = URL(fileURLWithPath: "/Applications/Frazia.app")
        let candidates = [
            current,
            URL(fileURLWithPath: "/Users/tester/Downloads/Frazia.app"),
            URL(fileURLWithPath: "/Users/tester/VoiceHelper/build/Frazia.app"),
            URL(fileURLWithPath: "/Users/tester/Downloads/Frazia.app"),
            URL(fileURLWithPath: "/Volumes/Frazia/Frazia.app"),
            URL(fileURLWithPath: "/private/var/folders/ab/cd/T/AppTranslocation/1/d/Frazia.app"),
            URL(fileURLWithPath: "/Users/tester/.Trash/Frazia.app"),
            URL(fileURLWithPath: "/Users/tester/Missing/Frazia.app"),
        ]
        let existing: Set<String> = [
            "/Applications/Frazia.app",
            "/Users/tester/Downloads/Frazia.app",
            "/Users/tester/VoiceHelper/build/Frazia.app",
            "/Volumes/Frazia/Frazia.app",
            "/private/var/folders/ab/cd/T/AppTranslocation/1/d/Frazia.app",
            "/Users/tester/.Trash/Frazia.app",
        ]

        let duplicates = Permissions.duplicateApplicationURLs(
            bundleID: "dev.voicehelper.VoiceHelper",
            currentBundleURL: current,
            homeDirectoryURL: home,
            registeredURLs: { _ in candidates },
            fileExists: { existing.contains($0) }
        )
        XCTAssertEqual(duplicates.map(\.path), [
            "/Users/tester/Downloads/Frazia.app",
            "/Users/tester/VoiceHelper/build/Frazia.app",
        ])

        let devDuplicates = Permissions.duplicateApplicationURLs(
            bundleID: "dev.voicehelper.VoiceHelper.dev",
            currentBundleURL: URL(fileURLWithPath: "/Users/tester/VoiceHelper/build/Frazia Dev.app"),
            homeDirectoryURL: home,
            registeredURLs: { _ in candidates },
            fileExists: { _ in true }
        )
        XCTAssertEqual(devDuplicates, [])
    }

    func testResetAndPromptValidatesBundleIDAndAlwaysOpensSettings() {
        for invalid in [nil, "", "All", "--all", "-f", ".leading.dot", "trailing.dot.", "has space.app"] {
            var resetCalled = false
            var promptCalled = false
            var settingsOpened = false
            let outcome = Permissions.resetAndPromptForAccessibility(
                bundleID: invalid,
                runReset: { _ in resetCalled = true; return true },
                prompt: { promptCalled = true },
                openSettings: { settingsOpened = true }
            )
            XCTAssertEqual(outcome, .resetFailed, "Expected failure for \(String(describing: invalid))")
            XCTAssertFalse(resetCalled)
            XCTAssertFalse(promptCalled)
            XCTAssertTrue(settingsOpened)
        }

        var events: [String] = []
        let okOutcome = Permissions.resetAndPromptForAccessibility(
            bundleID: "dev.voicehelper.VoiceHelper",
            runReset: { id in events.append("reset:\(id)"); return true },
            prompt: { events.append("prompt") },
            openSettings: { events.append("open") }
        )
        XCTAssertEqual(okOutcome, .resetAndPrompted)
        XCTAssertEqual(events, ["reset:dev.voicehelper.VoiceHelper", "prompt", "open"])

        events.removeAll()
        let failedOutcome = Permissions.resetAndPromptForAccessibility(
            bundleID: "dev.voicehelper.VoiceHelper",
            runReset: { id in events.append("reset:\(id)"); return false },
            prompt: { events.append("prompt") },
            openSettings: { events.append("open") }
        )
        XCTAssertEqual(failedOutcome, .resetFailed)
        XCTAssertEqual(events, ["reset:dev.voicehelper.VoiceHelper", "prompt", "open"])
    }
}
