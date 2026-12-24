import Foundation

extension AppState {
    enum SettingsTab: String, CaseIterable, Hashable, Identifiable, Sendable {
        case general, microphone, recognition, insertion, apps, dictionary, history, shortcuts
        var id: String { rawValue }

        static func migrated(stored: String?) -> Self {
            guard let stored, let tab = Self(rawValue: stored), visible.contains(tab) else { return .general }
            return tab
        }
    }

    enum Phase: Equatable {
        case idle
        case recording
        case transcribing
        case inserting
    }

    /// A refused insertion with the recognized text kept for Paste Here / Copy.
    struct NeedsAction: Equatable {
        var reason: InsertionReason
        var text: String
        var partial = false

        var title: String { partial ? String(localized: "Partly inserted") : String(localized: "Not inserted") }
        /// The one-line reason under the title.
        var detail: String { reason.shortMessage }
        var warning: String? {
            partial ? String(localized: "Some text may already be in the field. Check it before pasting to avoid duplicates.") : nil
        }
        var opensAccessibilitySettings: Bool { reason == .permissionDenied && !partial }

        init(reason: InsertionReason, text: String, partial: Bool = false) {
            self.reason = reason; self.text = text; self.partial = partial
        }
        init?(_ outcome: InsertionOutcome, text: String) {
            guard outcome.isFailure, let reason = outcome.reason else { return nil }
            self.init(reason: reason, text: text, partial: outcome.typingProgress != nil)
        }
    }

    struct Problem: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case noSpeech(microphone: String, quiet: Bool)
            case microphoneDenied
            case modelDownloading(progress: Double, model: String)
            case modelMissing(model: String)
        }

        var kind: Kind

        /// Setup problems wait for the user (amber); a download in progress is
        /// informational (accent). Red stays for real failures.
        var tone: Tone {
            switch kind {
            case .noSpeech, .microphoneDenied, .modelMissing: return .attention
            case .modelDownloading: return .accent
            }
        }

        var symbol: String {
            switch kind {
            case .noSpeech: return "mic.fill"
            case .microphoneDenied: return "mic.slash.fill"
            case .modelDownloading: return "arrow.down.circle.fill"
            case .modelMissing: return "exclamationmark.triangle.fill"
            }
        }

        var isModelDownloading: Bool {
            if case .modelDownloading = kind { return true }
            return false
        }

        var title: String {
            switch kind {
            case .noSpeech(_, let quiet):
                return quiet ? String(localized: "Sound is too quiet") : String(localized: "No speech detected")
            case .microphoneDenied:
                return String(localized: "Microphone access is not allowed")
            case .modelDownloading(_, let model):
                return String(localized: "Downloading model \(model)")
            case .modelMissing(let model):
                return String(localized: "Model \(model) is not downloaded")
            }
        }

        var detail: String {
            switch kind {
            case .noSpeech(let microphone, _):
                return String(localized: "Input: \(microphone)")
            case .microphoneDenied:
                return String(localized: "Allow access so Frazia can hear you.")
            case .modelDownloading:
                return String(localized: "Your recording is saved and will be recognized when the download finishes.")
            case .modelMissing:
                return String(localized: "Download the model or switch to a cloud engine.")
            }
        }
    }

    /// Result shown under the overlay after a dictation ends. One value replaces the
    /// old message-plus-flag pair, so a success can never carry an error style.
    enum HUDResult: Equatable {
        case none
        case inserted(words: Int, submitted: Bool = false)
        case copied(noField: Bool)
        case notice(String)
        case failure(String)
        case needsAction(NeedsAction)
        case problem(Problem)

        static var copied: Self { .copied(noField: false) }

        var isFailure: Bool {
            switch self {
            case .failure, .problem: return true
            default: return false
            }
        }
        var needsAction: NeedsAction? { if case .needsAction(let value) = self { return value }; return nil }
        var problem: Problem? { if case .problem(let value) = self { return value }; return nil }
        /// Results that wait for the user keep Esc registered so it can close them.
        var dismissibleByEscape: Bool { isFailure || needsAction != nil || problem != nil }
        var message: String {
            switch self {
            case .none: return ""
            case .inserted(let words, let submitted):
                return submitted ? String(localized: "Inserted · Return pressed") : String(localized: "Inserted · \(words) words")
            case .copied(let noField):
                return noField ? String(localized: "Copied · ⌘V to paste") : String(localized: "Copied")
            case .notice(let message), .failure(let message): return message
            case .needsAction(let action): return action.title
            case .problem(let problem): return problem.title
            }
        }
        /// How long the result stays; nil keeps it until it is dismissed.
        var displayDuration: TimeInterval? {
            switch self {
            case .none, .needsAction, .problem: return nil
            case .inserted: return 0.9
            case .copied(let noField): return noField ? 2.0 : 0.9
            case .notice: return 2.5
            case .failure: return 6
            }
        }
    }
}
