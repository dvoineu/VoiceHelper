import AppKit
import SwiftUI

struct PermissionIconBadge: View {
    let target: PermissionGuideTarget
    var granted: Bool = false

    private var symbol: String {
        switch target {
        case .microphone: return "mic.fill"
        case .accessibility: return "accessibility"
        }
    }

    private var tint: Color {
        granted ? Tone.success.color : Tone.accent.color
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.14))
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 38, height: 38)
        .accessibilityHidden(true)
    }
}

/// Shared permission card used in both Onboarding and Settings → General.
/// When its permission is active in System Settings, the card smoothly swaps
/// into a dashed placeholder slot while the floating guide panel flies across.
struct PermissionGuideCard: View {
    let target: PermissionGuideTarget
    let sourceID: String
    let granted: Bool
    let compact: Bool
    @ObservedObject var coordinator: PermissionGuideCoordinator
    let onAllow: () -> Void

    init(
        target: PermissionGuideTarget,
        sourceID: String,
        granted: Bool,
        compact: Bool = false,
        coordinator: PermissionGuideCoordinator = .shared,
        onAllow: @escaping () -> Void
    ) {
        self.target = target
        self.sourceID = sourceID
        self.granted = granted
        self.compact = compact
        self.coordinator = coordinator
        self.onAllow = onAllow
    }

    private var title: String {
        switch target {
        case .microphone: return String(localized: "Microphone")
        case .accessibility: return String(localized: "Accessibility")
        }
    }

    private var subtitle: String {
        switch target {
        case .microphone: return String(localized: "Let Frazia hear your voice when you dictate.")
        case .accessibility: return String(localized: "Let Frazia insert text where you are typing.")
        }
    }

    private var isDetached: Bool { coordinator.isDetached(sourceID: sourceID) }
    private var isOpening: Bool { coordinator.isOpening(sourceID: sourceID) }
    private var isBlockedByOtherCard: Bool { coordinator.isAnotherCardActive(excluding: sourceID) }
    private var cornerRadius: CGFloat { compact ? 12 : 16 }
    private var minHeight: CGFloat { compact ? 64 : 78 }

    var body: some View {
        ZStack {
            if isDetached {
                dashedSlot
            } else {
                cardBody
            }
        }
        .frame(minHeight: minHeight)
        .background(PermissionCardAnchor(id: sourceID, coordinator: coordinator))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title), \(granted ? String(localized: "Allowed") : String(localized: "Not allowed"))"))
    }

    private var dashedSlot: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Text(String(localized: "Complete in System Settings"))
                .font(.caption.weight(.semibold))
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])
                )
        )
    }

    private var cardBody: some View {
        HStack(spacing: 14) {
            PermissionIconBadge(target: target, granted: granted)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(compact ? .body.weight(.semibold) : .headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            if granted {
                StatusBadge(String(localized: "Allowed"), tone: .success)
            } else if isOpening {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 68)
            } else {
                Button(String(localized: "Allow…"), action: onAllow)
                    .buttonStyle(.borderedProminent)
                    .controlSize(compact ? .small : .regular)
                    .disabled(isBlockedByOtherCard)
            }
        }
        .padding(.horizontal, compact ? 12 : 16)
        .padding(.vertical, compact ? 10 : 14)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    granted ? Tone.success.color.opacity(0.28) : Color.primary.opacity(0.10),
                    lineWidth: 1
                )
        )
        .opacity(isBlockedByOtherCard && !granted ? 0.55 : 1)
    }
}
