import CoreGraphics
import Foundation

/// Where the dictation overlay appears. Replaces the old `showOverlay` switch.
enum OverlayMode: String, CaseIterable, Identifiable, Sendable {
    case nearText, bottom, hidden
    var id: String { rawValue }
    var label: String {
        switch self {
        case .nearText: return String(localized: "Near text")
        case .bottom: return String(localized: "Bottom of screen")
        case .hidden: return String(localized: "Hidden")
        }
    }

    /// A stored mode wins; otherwise the legacy `showOverlay = false` means hidden.
    static func migrated(stored: String?, legacyShowOverlay: Bool?) -> OverlayMode {
        if let stored, let mode = OverlayMode(rawValue: stored) { return mode }
        return legacyShowOverlay == false ? .hidden : .nearText
    }
}

struct OverlayScreen: Equatable, Sendable {
    var frame: CGRect
    var visibleFrame: CGRect
}

/// What the overlay is placed against. All rects are AppKit coordinates
/// (origin at the bottom left of the primary screen).
enum OverlayAnchor: Equatable, Sendable {
    case caret(CGRect)
    case field(CGRect)
    /// The bottom of a screen: the one holding `near`, or the fallback screen.
    case screen(near: CGRect?)

    var rect: CGRect? {
        switch self {
        case .caret(let rect), .field(let rect): return rect
        case .screen(let near): return near
        }
    }

    var name: String {
        switch self {
        case .caret: return "caret"
        case .field: return "field"
        case .screen: return "screen"
        }
    }
}

/// Pure placement rules: computed once per dictation, never from the pointer.
enum OverlayPlacement {
    static let lineGap: CGFloat = 8
    static let caretLead: CGFloat = 14
    static let edgeInset: CGFloat = 16
    static let dockClearance: CGFloat = 80
    static let maxCaretSide: CGFloat = 200
    static let tallField: CGFloat = 120
    /// A target captured this fast is shown at the caret without a move.
    static let directPlacementWindow: TimeInterval = 0.15

    /// AX reports rects from the top left of the primary screen; AppKit from its
    /// bottom left. `primaryHeight` is the primary screen's frame height.
    static func appKitRect(fromAX rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.minY - rect.height, width: rect.width, height: rect.height)
    }

    static func plausibleCaret(_ rect: CGRect, screens: [OverlayScreen]) -> Bool {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return false }
        guard rect.height > 0, rect.width >= 0, rect.width <= maxCaretSide, rect.height <= maxCaretSide else { return false }
        let point = CGPoint(x: rect.minX, y: rect.midY)
        return screens.contains { $0.frame.contains(point) }
    }

    static func plausibleField(_ rect: CGRect, screens: [OverlayScreen]) -> Bool {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return false }
        guard rect.width > 0, rect.height > 0 else { return false }
        return screens.contains { $0.frame.intersects(rect) }
    }

    /// Caret → focused field → screen. Inputs are raw AX rects.
    static func anchor(caretAX: CGRect?, fieldAX: CGRect?, screens: [OverlayScreen]) -> OverlayAnchor {
        guard let primary = screens.first else { return .screen(near: nil) }
        let height = primary.frame.maxY
        let caret = caretAX.map { appKitRect(fromAX: $0, primaryHeight: height) }
        let field = fieldAX.map { appKitRect(fromAX: $0, primaryHeight: height) }
        if let caret, plausibleCaret(caret, screens: screens) { return .caret(caret) }
        if let field, plausibleField(field, screens: screens) { return .field(field) }
        return .screen(near: field ?? caret)
    }

    static func screen(containing rect: CGRect?, screens: [OverlayScreen], fallback: OverlayScreen?) -> OverlayScreen? {
        if let rect {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let hit = screens.first(where: { $0.frame.contains(center) }) { return hit }
            if let hit = screens.first(where: { $0.frame.intersects(rect) }) { return hit }
        }
        return fallback ?? screens.first
    }

    /// The panel's top-left corner (AppKit: x, maxY). The overlay keeps this
    /// corner when it changes size.
    static func topLeft(for anchor: OverlayAnchor, size: CGSize, screens: [OverlayScreen],
                        fallback: OverlayScreen?) -> CGPoint {
        let line: CGRect
        let lead: CGFloat
        switch anchor {
        case .caret(let rect):
            line = rect; lead = caretLead
        case .field(let rect):
            guard rect.height <= tallField else {
                // A large editor: sit inside its visible bottom edge.
                guard let screen = screen(containing: rect, screens: screens, fallback: fallback) else { return .zero }
                let visible = screen.visibleFrame
                let bottom = max(rect.minY, visible.minY) + lineGap
                return CGPoint(x: clampX(rect.minX + lineGap, width: size.width, in: visible),
                               y: min(bottom + size.height, visible.maxY))
            }
            line = rect; lead = 0
        case .screen(let near):
            guard let screen = screen(containing: near, screens: screens, fallback: fallback) else { return .zero }
            let visible = screen.visibleFrame
            return CGPoint(x: clampX(visible.midX - size.width / 2, width: size.width, in: visible),
                           y: visible.minY + dockClearance + size.height)
        }
        guard let screen = screen(containing: line, screens: screens, fallback: fallback) else { return .zero }
        let visible = screen.visibleFrame
        var top = line.minY - lineGap
        if top - size.height < visible.minY { top = line.maxY + lineGap + size.height }
        top = min(top, visible.maxY)
        return CGPoint(x: clampX(line.minX - lead, width: size.width, in: visible), y: top)
    }

    static func usableMaxSize(in visible: CGRect) -> CGSize {
        CGSize(width: max(160, visible.width - 2 * edgeInset),
               height: max(120, visible.height - 2 * edgeInset))
    }

    static func clampX(_ x: CGFloat, width: CGFloat, in visible: CGRect) -> CGFloat {
        let low = visible.minX + edgeInset
        let high = visible.maxX - edgeInset - width
        if high < low {
            return visible.minX + max(0, (visible.width - width) / 2)
        }
        return min(max(x, low), high)
    }

    static func clampY(_ y: CGFloat, height: CGFloat, in visible: CGRect) -> CGFloat {
        let low = visible.minY + edgeInset
        let high = visible.maxY - edgeInset - height
        if high < low {
            return visible.minY + max(0, (visible.height - height) / 2)
        }
        return min(max(y, low), high)
    }

    /// Preserve the corner when there is room, otherwise move the whole panel
    /// into the same screen's usable area, including after a capsule grows.
    static func frame(topLeft: CGPoint, size: CGSize, in visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        return CGRect(x: clampX(topLeft.x, width: width, in: visible),
                      y: clampY(topLeft.y - height, height: height, in: visible),
                      width: width, height: height)
    }

    /// Clamp an arbitrary AppKit window frame into `visible`.
    static func clampedFrame(_ rect: CGRect, in visible: CGRect) -> CGRect {
        frame(topLeft: CGPoint(x: rect.minX, y: rect.maxY), size: rect.size, in: visible)
    }

    /// Compute the session frame for `size` without mutating the initial anchor:
    /// `.screen` stays horizontally centered for the new width and grows upward
    /// above the Dock, while `.caret` and `.field` keep `anchorTopLeft` when
    /// there is room and clamp cleanly into `screen.visibleFrame`.
    static func sessionFrame(anchor: OverlayAnchor, anchorTopLeft: CGPoint?, size: CGSize,
                             in screen: OverlayScreen) -> CGRect {
        let corner: CGPoint
        switch anchor {
        case .screen:
            corner = topLeft(for: anchor, size: size, screens: [screen], fallback: screen)
        case .caret, .field:
            corner = anchorTopLeft ?? topLeft(for: anchor, size: size, screens: [screen], fallback: screen)
        }
        return frame(topLeft: corner, size: size, in: screen.visibleFrame)
    }
}

/// How carefully dictated text is delivered.
enum InsertionReliability: String, CaseIterable, Identifiable, Sendable {
    case fast, balanced, strict
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fast: return String(localized: "Fast")
        case .balanced: return String(localized: "Balanced")
        case .strict: return String(localized: "Strict")
        }
    }
    var summary: String {
        switch self {
        case .fast: return String(localized: "Inserts right away while the same app stays in front.")
        case .balanced: return String(localized: "Checks that the cursor has not moved before inserting.")
        case .strict: return String(localized: "Also confirms the inserted text afterwards. Slower.")
        }
    }
    /// Read back the inserted range ("Verify inserted text").
    var verifies: Bool { self == .strict }
    /// Skip the field/caret re-check when the original app is still in front.
    var relaxedTarget: Bool { self == .fast }

    static func migrated(stored: String?, legacyVerify: Bool) -> InsertionReliability {
        if let stored, let value = InsertionReliability(rawValue: stored) { return value }
        return legacyVerify ? .strict : .balanced
    }
}
