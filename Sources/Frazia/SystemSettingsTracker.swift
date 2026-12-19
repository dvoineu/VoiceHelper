import AppKit
import CoreGraphics

@MainActor
protocol SystemSettingsTracking {
    func currentSnapshot() -> SystemSettingsWindowSnapshot?
    func isAllowedAppFrontmost() -> Bool
    func isSystemAuthActive() -> Bool
}

/// Observes System Settings' on-screen window geometry via CoreGraphics
/// without requiring Accessibility or Screen Recording permissions.
@MainActor
struct LiveSystemSettingsTracker: SystemSettingsTracking {
    static let systemSettingsBundleID = "com.apple.systempreferences"
    static let authAgentBundleIDs: Set<String> = [
        "com.apple.SecurityAgent",
        "com.apple.LocalAuthentication.UIAgent",
        "com.apple.CoreServicesUIAgent",
        "com.apple.UserNotificationCenter",
    ]

    private var allowedBundleIDs: Set<String> {
        var ids = Self.authAgentBundleIDs
        ids.insert(Self.systemSettingsBundleID)
        if let own = Bundle.main.bundleIdentifier {
            ids.insert(own)
        }
        return ids
    }

    func currentSnapshot() -> SystemSettingsWindowSnapshot? {
        guard let settingsApp = NSRunningApplication.runningApplications(
            withBundleIdentifier: Self.systemSettingsBundleID
        ).first, !settingsApp.isHidden else {
            return nil
        }

        guard let primaryHeight = NSScreen.screens.first?.frame.height, primaryHeight > 0 else {
            return nil
        }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        var bundleCache: [pid_t: String] = [:]
        var entries: [PermissionGuideWindowEntry] = []
        entries.reserveCapacity(rawList.count)

        for info in rawList {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }
            var cgBounds = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict, &cgBounds) else { continue }
            let windowNumber = (info[kCGWindowNumber as String] as? CGWindowID) ?? 0
            let alpha = CGFloat((info[kCGWindowAlpha as String] as? Double) ?? 1.0)
            let bundleID: String?
            if let cached = bundleCache[pid] {
                bundleID = cached.isEmpty ? nil : cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                bundleCache[pid] = resolved
                bundleID = resolved.isEmpty ? nil : resolved
            }
            entries.append(PermissionGuideWindowEntry(
                windowNumber: windowNumber,
                ownerPID: pid,
                layer: layer,
                alpha: alpha,
                cgBounds: cgBounds,
                ownerBundleID: bundleID
            ))
        }

        return PermissionGuidePlacement.pickSystemSettingsWindow(
            from: entries,
            targetPID: settingsApp.processIdentifier,
            allowedOwnerPIDs: [ProcessInfo.processInfo.processIdentifier],
            allowedBundleIDs: allowedBundleIDs,
            primaryScreenHeight: primaryHeight
        )
    }

    func isAllowedAppFrontmost() -> Bool {
        guard let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            return false
        }
        return allowedBundleIDs.contains(frontID)
    }

    func isSystemAuthActive() -> Bool {
        guard let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            return false
        }
        return Self.authAgentBundleIDs.contains(frontID)
    }
}
