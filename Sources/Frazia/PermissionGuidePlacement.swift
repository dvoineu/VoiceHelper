import CoreGraphics
import Foundation

enum PermissionGuideTarget: String, Equatable, Sendable {
    case microphone
    case accessibility

    var pane: Permissions.Pane {
        switch self {
        case .microphone: return .microphone
        case .accessibility: return .accessibility
        }
    }

    var supportsAppDrop: Bool {
        self == .accessibility
    }
}

struct PermissionGuideWindowEntry: Equatable, Sendable {
    let windowNumber: CGWindowID
    let ownerPID: pid_t
    let layer: Int
    let alpha: CGFloat
    /// Quartz screen coordinates (origin at the top-left of the primary screen).
    let cgBounds: CGRect
    let ownerBundleID: String?
}

struct SystemSettingsWindowSnapshot: Equatable, Sendable {
    let windowNumber: CGWindowID
    /// AppKit screen coordinates (origin at the bottom-left of the primary screen).
    let frame: CGRect
    let isOccludedByUnrelatedWindow: Bool
}

/// Pure placement and window-selection rules for the floating System Settings
/// permission guide. All returned rects are in AppKit screen coordinates.
enum PermissionGuidePlacement {
    static let dockInset: CGFloat = 8
    static let dockHeightDrag: CGFloat = 114
    static let dockHeightDragWithFallback: CGFloat = 166
    static let dockHeightToggle: CGFloat = 108
    static let dockHeightGranted: CGFloat = 88
    static let sidebarOverlapOffset: CGFloat = 152
    static let minDockWidth: CGFloat = 340
    static let maxDockWidth: CGFloat = 520
    static let windowGap: CGFloat = 16
    static let minSettingsWidth: CGFloat = 400
    static let minSettingsHeight: CGFloat = 300
    static let occlusionThreshold: CGFloat = 0.55

    static func appKitRect(fromCGBounds cgBounds: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        OverlayPlacement.appKitRect(fromAX: cgBounds, primaryHeight: primaryScreenHeight)
    }

    /// Selects the frontmost main System Settings window from a front-to-back
    /// `CGWindowListCopyWindowInfo` snapshot without requiring Accessibility or
    /// Screen Recording permissions.
    static func pickSystemSettingsWindow(
        from entries: [PermissionGuideWindowEntry],
        targetPID: pid_t,
        allowedOwnerPIDs: Set<pid_t>,
        allowedBundleIDs: Set<String>,
        primaryScreenHeight: CGFloat
    ) -> SystemSettingsWindowSnapshot? {
        guard primaryScreenHeight > 0 else { return nil }
        guard let matchIndex = entries.firstIndex(where: { entry in
            entry.ownerPID == targetPID
                && entry.layer == 0
                && entry.alpha > 0.01
                && entry.cgBounds.width >= minSettingsWidth
                && entry.cgBounds.height >= minSettingsHeight
        }) else {
            return nil
        }

        let match = entries[matchIndex]
        let settingsFrame = appKitRect(fromCGBounds: match.cgBounds, primaryScreenHeight: primaryScreenHeight)
        let dockBand = rawDockRect(for: settingsFrame, height: dockHeightDrag)
        let dockArea = max(1, dockBand.width * dockBand.height)

        var occluded = false
        for front in entries[..<matchIndex] {
            guard front.layer == 0,
                  front.alpha > 0.1,
                  front.ownerPID != targetPID,
                  !allowedOwnerPIDs.contains(front.ownerPID) else {
                continue
            }
            if let bundleID = front.ownerBundleID, allowedBundleIDs.contains(bundleID) {
                continue
            }
            let frontFrame = appKitRect(fromCGBounds: front.cgBounds, primaryScreenHeight: primaryScreenHeight)
            let overlap = dockBand.intersection(frontFrame)
            if !overlap.isNull && (overlap.width * overlap.height) / dockArea >= occlusionThreshold {
                occluded = true
                break
            }
        }

        return SystemSettingsWindowSnapshot(
            windowNumber: match.windowNumber,
            frame: settingsFrame,
            isOccludedByUnrelatedWindow: occluded
        )
    }

    /// Computes the floating dock frame pinned to the bottom-right detail area
    /// of System Settings, clamped to the containing display's `visibleFrame`.
    static func dockFrame(for settingsFrame: CGRect, height: CGFloat, screens: [OverlayScreen]) -> CGRect {
        let raw = rawDockRect(for: settingsFrame, height: height)
        guard let screen = OverlayPlacement.screen(containing: settingsFrame, screens: screens, fallback: screens.first) else {
            return raw
        }
        return OverlayPlacement.clampedFrame(raw, in: screen.visibleFrame)
    }

    /// Computes a side-by-side frame for the Frazia window only when System
    /// Settings overlaps it. Returns `nil` if the two windows already sit clear
    /// of each other or if moving would not reduce overlap.
    static func companionWindowFrame(
        sourceFrame: CGRect,
        avoiding settingsFrame: CGRect,
        screens: [OverlayScreen]
    ) -> CGRect? {
        let paddedSettings = settingsFrame.insetBy(dx: -8, dy: -8)
        guard sourceFrame.intersects(paddedSettings) else { return nil }
        guard let screen = OverlayPlacement.screen(containing: settingsFrame, screens: screens, fallback: screens.first) else {
            return nil
        }

        let visible = screen.visibleFrame
        let currentOverlap = overlapArea(sourceFrame, settingsFrame)
        let idealY = settingsFrame.midY - sourceFrame.height / 2

        let rightRaw = CGRect(
            x: settingsFrame.maxX + windowGap,
            y: idealY,
            width: sourceFrame.width,
            height: sourceFrame.height
        )
        let leftRaw = CGRect(
            x: settingsFrame.minX - windowGap - sourceFrame.width,
            y: idealY,
            width: sourceFrame.width,
            height: sourceFrame.height
        )

        let rightCandidate = OverlayPlacement.clampedFrame(rightRaw, in: visible)
        let leftCandidate = OverlayPlacement.clampedFrame(leftRaw, in: visible)

        let rightOverlap = overlapArea(rightCandidate, settingsFrame)
        let leftOverlap = overlapArea(leftCandidate, settingsFrame)

        // Prefer the right side on tie (matching the side-by-side layout).
        let best: CGRect
        let bestOverlap: CGFloat
        if rightOverlap <= leftOverlap {
            best = rightCandidate
            bestOverlap = rightOverlap
        } else {
            best = leftCandidate
            bestOverlap = leftOverlap
        }

        guard bestOverlap < currentOverlap - 1 else { return nil }
        return best
    }

    /// Cubic ease-out interpolation for smooth card flight between windows.
    static func interpolatedRect(from start: CGRect, to end: CGRect, progress rawProgress: CGFloat) -> CGRect {
        let t = max(0, min(1, rawProgress))
        let eased = 1 - pow(1 - t, 3)
        return CGRect(
            x: start.origin.x + (end.origin.x - start.origin.x) * eased,
            y: start.origin.y + (end.origin.y - start.origin.y) * eased,
            width: start.size.width + (end.size.width - start.size.width) * eased,
            height: start.size.height + (end.size.height - start.size.height) * eased
        )
    }

    private static func rawDockRect(for settingsFrame: CGRect, height: CGFloat) -> CGRect {
        let availableWidth = max(120, settingsFrame.width - dockInset * 2)
        let detailWidth = settingsFrame.width - sidebarOverlapOffset - dockInset
        let width = min(availableWidth, min(maxDockWidth, max(minDockWidth, detailWidth)))
        let clampedHeight = min(height, max(72, settingsFrame.height - dockInset * 2))
        return CGRect(
            x: settingsFrame.maxX - dockInset - width,
            y: settingsFrame.minY + dockInset,
            width: width,
            height: clampedHeight
        )
    }

    private static func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return intersection.width * intersection.height
    }
}
