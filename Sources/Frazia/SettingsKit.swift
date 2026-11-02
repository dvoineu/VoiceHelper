import AppKit
import SwiftUI

/// Semantic colour roles from the reference design. Views use `Tone` instead of
/// raw `.red`, `.orange` or `.green`, so dark mode and Increased Contrast
/// stay consistent across settings, history and the overlay.
enum Tone: Equatable, Sendable {
    case accent      // selection, primary button          #2F5BEA
    case recording   // only the recording dot             #E5484D
    case attention   // needs the user: not inserted, no access  #D9822B
    case success     // inserted, granted                  #2F9E5B
    case failure     // key rejected, shortcut conflict    #D1242F
    case neutral

    var color: Color { Color(nsColor: nsColor) }

    /// The same colour for AppKit surfaces such as the status menu.
    var nsColor: NSColor {
        switch self {
        case .accent: return .controlAccentColor
        case .recording: return .systemRed
        case .attention: return .systemOrange
        case .success: return .systemGreen
        case .failure: return .systemRed
        case .neutral: return .secondaryLabelColor
        }
    }

    /// Pale fill behind a badge or an inline notice.
    var fill: Color { color.opacity(self == .neutral ? 0.12 : 0.14) }

    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.triangle.fill"
        case .failure: return "exclamationmark.circle.fill"
        case .recording: return "record.circle.fill"
        case .accent, .neutral: return "info.circle.fill"
        }
    }
}

/// One-line explanation under a setting; extended details belong in README.
struct SettingCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Capsule status pill ("Allowed", "In use", "Not inserted").
struct StatusBadge: View {
    let text: String
    let tone: Tone

    init(_ text: String, tone: Tone) {
        self.text = text
        self.tone = tone
    }

    init(status: SavedDictation.HistoryStatus) {
        self.init(status.title, tone: status.tone)
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tone.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tone.fill))
            .accessibilityLabel(Text(text))
    }
}

extension SavedDictation.HistoryStatus {
    var tone: Tone {
        switch self {
        case .inserted: return .success
        case .notInserted: return .attention
        case .interrupted, .failed: return .failure
        case .unconfirmed, .inProgress, .ready: return .neutral
        }
    }
}

/// Actionable or informational banner row inside a settings group or detail pane.
struct InlineNotice: View {
    let tone: Tone
    let text: String
    var detail: String? = nil
    var trailing: String? = nil
    var action: (title: String, handler: () -> Void)? = nil

    init(tone: Tone, text: String, detail: String? = nil, trailing: String? = nil,
         action: (String, () -> Void)? = nil) {
        self.tone = tone
        self.text = text
        self.detail = detail
        self.trailing = trailing
        if let action {
            self.action = (title: action.0, handler: action.1)
        }
    }

    var body: some View {
        HStack(alignment: detail == nil ? .center : .top, spacing: 8) {
            Image(systemName: tone.symbol)
                .foregroundStyle(tone.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let action {
                Button(action.title, action: action.handler)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tone.fill))
        .accessibilityElement(children: .combine)
    }
}

/// Renders a keyboard shortcut or key like a physical keycap (`⌥ Space`, `esc`, `⇧`).
struct KeyCap: View {
    let keys: String
    var isRecording: Bool = false

    init(_ keys: String, isRecording: Bool = false) {
        self.keys = keys
        self.isRecording = isRecording
    }

    var body: some View {
        Text(keys)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isRecording ? Tone.accent.color : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isRecording ? Tone.accent.color : Color.secondary.opacity(0.35), lineWidth: isRecording ? 1.5 : 1)
            )
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isRecording ? Tone.accent.color : Color.secondary.opacity(0.35))
                    .frame(height: 1)
                    .padding(.horizontal, 1)
            }
            .accessibilityLabel(Text(Hotkey.spokenName(keys)))
    }
}

extension Hotkey {
    /// Spaced display for keycaps ("⌥ Space", "⌥ ⇧ V").
    var keyCapDisplay: String {
        var parts: [String] = []
        if modifiers & UInt32(4096) != 0 { parts.append("⌃") } // controlKey
        if modifiers & UInt32(2048) != 0 { parts.append("⌥") } // optionKey
        if modifiers & UInt32(512) != 0 { parts.append("⇧") }  // shiftKey
        if modifiers & UInt32(256) != 0 { parts.append("⌘") }  // cmdKey
        let suffix = display.drop(while: { ["⌃", "⌥", "⇧", "⌘"].contains($0) })
        parts.append(String(suffix))
        return parts.joined(separator: " ")
    }

    /// Spoken label for VoiceOver ("Option Space", "Escape").
    static func spokenName(_ keys: String) -> String {
        let trimmed = keys.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "esc" || trimmed == "⎋" {
            return String(localized: "Escape")
        }
        var remaining = trimmed
        var words: [String] = []
        let map: [(Character, String)] = [
            ("⌃", String(localized: "Control")),
            ("⌥", String(localized: "Option")),
            ("⇧", String(localized: "Shift")),
            ("⌘", String(localized: "Command")),
        ]
        var changed = true
        while changed, let first = remaining.first {
            changed = false
            if first == " " {
                remaining.removeFirst()
                changed = true
                continue
            }
            for (symbol, word) in map where first == symbol {
                words.append(word)
                remaining.removeFirst()
                changed = true
                break
            }
        }
        let rest = remaining.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty {
            switch rest {
            case "Space": words.append(String(localized: "Space"))
            case "↩": words.append(String(localized: "Return"))
            case "⌫": words.append(String(localized: "Delete"))
            case "⇥": words.append(String(localized: "Tab"))
            case "⎋": words.append(String(localized: "Escape"))
            default: words.append(rest)
            }
        }
        return words.isEmpty ? trimmed : words.joined(separator: " ")
    }
}

/// Keyboard- and VoiceOver-accessible card for choosing one of 2–3 options.
struct ChoiceCard: View {
    let title: String
    var subtitle: String? = nil
    let detail: String
    let isOn: Bool
    var badge: String? = nil
    let action: () -> Void

    init(title: String, subtitle: String? = nil, detail: String, isOn: Bool, badge: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.isOn = isOn
        self.badge = badge
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isOn ? Tone.accent.color : .secondary)
                        .font(.system(size: 13, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let badge {
                        StatusBadge(badge, tone: .accent)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.primary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(ChoiceCardButtonStyle(isOn: isOn))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct ChoiceCardButtonStyle: ButtonStyle {
    let isOn: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? Tone.accent.fill : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isOn ? Tone.accent.color : Color.secondary.opacity(0.28), lineWidth: isOn ? 2 : 1)
            )
            .opacity(configuration.isPressed ? 0.88 : 1)
    }
}

/// 24-segment microphone input meter: green up to 70%, amber above 70%.
struct LevelMeter: View {
    let level: Float
    static let segmentCount = 24
    static let greenLimit = 17 // 17 / 24 ≈ 70.8%

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<Self.segmentCount, id: \.self) { index in
                let threshold = Float(index + 1) / Float(Self.segmentCount)
                let clamped = level.isFinite ? min(1, max(0, level)) : 0
                let active = clamped >= threshold - (0.5 / Float(Self.segmentCount))
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(active ? Self.segmentTone(for: index).color : Color.secondary.opacity(0.2))
                    .frame(maxWidth: .infinity, minHeight: 8, maxHeight: 8)
            }
        }
        .frame(height: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Microphone input level")))
        .accessibilityValue(Text(String(localized: "\(Int(((level.isFinite ? min(1, max(0, level)) : 0) * 100).rounded())) percent")))
    }

    static func segmentTone(for index: Int) -> Tone {
        index < greenLimit ? .success : .attention
    }
}

/// Verdict badge shown next to `LevelMeter` based on the 2-second peak level.
enum MicLevelVerdict: Equatable, Sendable {
    case silent, quiet, good, loud

    static let silentDuration: TimeInterval = 2.0
    static let quietThreshold: Float = 0.15
    static let loudThreshold: Float = 0.85
    static let signalFloor: Float = 0.02

    init(peak: Float, silentFor: TimeInterval) {
        if silentFor >= Self.silentDuration { self = .silent }
        else if peak < Self.quietThreshold { self = .quiet }
        else if peak > Self.loudThreshold { self = .loud }
        else { self = .good }
    }

    var title: String {
        switch self {
        case .silent: return String(localized: "No signal")
        case .quiet: return String(localized: "Quiet")
        case .good: return String(localized: "Good level")
        case .loud: return String(localized: "Too loud")
        }
    }

    var tone: Tone {
        switch self {
        case .silent: return .failure
        case .quiet: return .attention
        case .good: return .success
        case .loud: return .attention
        }
    }
}

struct MicLevelTracker: Equatable, Sendable {
    struct Sample: Equatable, Sendable {
        let time: Date
        let level: Float
    }
    private(set) var samples: [Sample] = []
    private(set) var lastSignalAt: Date

    init(startedAt: Date = Date()) {
        self.lastSignalAt = startedAt
    }

    mutating func push(_ raw: Float, at now: Date = Date()) {
        let value = raw.isFinite ? min(1, max(0, raw)) : 0
        if value >= MicLevelVerdict.signalFloor {
            lastSignalAt = now
        }
        let cutoff = now.addingTimeInterval(-MicLevelVerdict.silentDuration)
        samples.removeAll { $0.time < cutoff }
        samples.append(Sample(time: now, level: value))
    }

    func verdict(at now: Date = Date()) -> MicLevelVerdict {
        let cutoff = now.addingTimeInterval(-MicLevelVerdict.silentDuration)
        let peak = samples.filter { $0.time >= cutoff }.map(\.level).max() ?? 0
        return MicLevelVerdict(peak: peak, silentFor: max(0, now.timeIntervalSince(lastSignalAt)))
    }
}

#if DEBUG
struct SettingsKit_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                StatusBadge("Allowed", tone: .success)
                StatusBadge("Not inserted", tone: .attention)
                StatusBadge("Error", tone: .failure)
                StatusBadge("Unconfirmed", tone: .neutral)
            }
            HStack(spacing: 8) {
                KeyCap("⌥ Space")
                KeyCap("esc")
                KeyCap("⇧")
            }
            InlineNotice(tone: .success, text: "Key works · nova-3", trailing: "checked 14:01")
            InlineNotice(tone: .failure, text: "⌘ Space is used by Spotlight. Choose a different shortcut.")
            HStack(spacing: 10) {
                ChoiceCard(title: "On this Mac", subtitle: "Whisper · free · offline", detail: "Audio never leaves this Mac", isOn: true, badge: "Recommended") {}
                ChoiceCard(title: "Deepgram", subtitle: "Text appears while you speak", detail: "Requires an API key", isOn: false) {}
            }
            LevelMeter(level: 0.62)
            SettingCaption("Speak in your normal voice: the bar should reach the green zone.")
        }
        .padding()
        .frame(width: 560)
    }
}
#endif
