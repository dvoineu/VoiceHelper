import Foundation

/// Local speech recognition backend for a downloaded model.
enum LocalASREngineKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case whisper
    case qwen3ASR
    case gemma4Audio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whisper: return "Whisper"
        case .qwen3ASR: return "Qwen3-ASR"
        case .gemma4Audio: return "Gemma 4 Audio"
        }
    }

    var badge: String {
        switch self {
        case .whisper: return "whisper.cpp"
        case .qwen3ASR: return "MLX"
        case .gemma4Audio: return "llama.cpp"
        }
    }

    var caption: String {
        switch self {
        case .whisper:
            return String(localized: "Proven offline recognition for 99 languages.")
        case .qwen3ASR:
            return String(localized: "Apple Silicon MLX model with strong Russian, English, and technical vocabulary.")
        case .gemma4Audio:
            return String(localized: "Multimodal audio model that transcribes and formats in a single pass.")
        }
    }
}

/// Whether a local model recognizes audio or refines recognized text.
enum LocalModelRole: String, Codable, Sendable {
    case speech
    case cleanup
}

/// Optional on-device text cleanup applied after speech recognition.
enum TextCleanupMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case fixErrors
    case polish

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return String(localized: "Off")
        case .fixErrors: return String(localized: "Fix errors and punctuation")
        case .polish: return String(localized: "Remove fillers and polish")
        }
    }

    var caption: String {
        switch self {
        case .off:
            return String(localized: "Insert text exactly as recognized.")
        case .fixErrors:
            return String(localized: "Fixes spelling, punctuation, and custom words without changing your phrasing.")
        case .polish:
            return String(localized: "Also removes hesitation sounds, repetitions, and false starts.")
        }
    }
}

/// Preconfigured on-device speech + cleanup modes adapted to the Mac's memory and chip.
enum LocalRecognitionPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case ultraFast
    case balanced
    case highAccuracy
    case maximumAccuracy

    struct ResolvedSpec: Equatable, Sendable {
        let primaryModelID: String
        let secondaryModelID: String
        let cleanupModelID: String
        let cleanupMode: TextCleanupMode
        let crossCheckEnabled: Bool
        let vadTrimSilenceEnabled: Bool
        let estimatedRAMGB: Double
        let minimumMemoryGB: Int
        let requiresAppleSilicon: Bool
        let isSupported: Bool
        let unsupportedReason: String?
        let requiredModelIDs: [String]
        let missingModelIDs: [String]
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ultraFast: return String(localized: "Quick Replies")
        case .balanced: return String(localized: "Everyday Text")
        case .highAccuracy: return String(localized: "Emails & Docs")
        case .maximumAccuracy: return String(localized: "Terms & Numbers")
        }
    }

    /// Supporting speed/accuracy tier badge shown alongside the scenario name.
    var qualityLabel: String {
        switch self {
        case .ultraFast: return String(localized: "Ultra-fast")
        case .balanced: return String(localized: "Standard")
        case .highAccuracy: return String(localized: "High accuracy")
        case .maximumAccuracy: return String(localized: "Maximum accuracy")
        }
    }

    var symbol: String {
        switch self {
        case .ultraFast: return "bolt.fill"
        case .balanced: return "text.bubble.fill"
        case .highAccuracy: return "envelope.fill"
        case .maximumAccuracy: return "number.square.fill"
        }
    }

    var whenToUse: String {
        switch self {
        case .ultraFast:
            return String(localized: "Best for instant replies and short notes with minimal memory usage.")
        case .balanced:
            return String(localized: "Best for everyday dictation: fast recognition while leaving plenty of free memory.")
        case .highAccuracy:
            return String(localized: "Best for emails, documents, and technical terms — cleans punctuation, fillers, and self-corrections.")
        case .maximumAccuracy:
            return String(localized: "Best for critical dictation with complex terms and numbers — verifies speech with two models.")
        }
    }

    var minimumMemoryGB: Int {
        switch self {
        case .ultraFast, .balanced, .highAccuracy: return 8
        case .maximumAccuracy: return 16
        }
    }

    var requiresAppleSilicon: Bool {
        switch self {
        case .ultraFast, .balanced: return false
        case .highAccuracy, .maximumAccuracy: return true
        }
    }

    /// Recommends the best default preset for this Mac's chip and unified memory.
    static func recommended(for hardware: MacHardware = .current) -> LocalRecognitionPreset {
        guard hardware.isAppleSilicon else { return .ultraFast }
        if hardware.memoryGB >= 24 { return .highAccuracy }
        return .balanced
    }

    static func hardwareSummary(for hardware: MacHardware = .current) -> String {
        let mac = String(localized: "\(hardware.chipName), \(String(hardware.memoryGB)) GB RAM")
        let rec = recommended(for: hardware).title
        let maxTitle = LocalRecognitionPreset.maximumAccuracy.title
        if !hardware.isAppleSilicon {
            return String(localized: "\(mac) — \(rec) keeps local dictation responsive. Cloud engines are faster on Intel Macs.")
        }
        if hardware.memoryGB < 16 {
            return String(localized: "\(mac) — \(rec) gives the best mix of accuracy and free memory. \(maxTitle) requires 16 GB+ RAM.")
        }
        if hardware.memoryGB < 24 {
            return String(localized: "\(mac) — \(rec) keeps plenty of memory free for other apps. All four modes are available.")
        }
        return String(localized: "\(mac) — \(rec) is ideal for everyday work, and \(maxTitle) is ready whenever you need top precision.")
    }

    func resolve(
        hardware: MacHardware = .current,
        isDownloaded: (String) -> Bool
    ) -> ResolvedSpec {
        let isHighMem = hardware.isAppleSilicon && hardware.memoryGB >= 16
        let supported: Bool
        let unsupportedReason: String?
        if requiresAppleSilicon && !hardware.isAppleSilicon {
            supported = false
            unsupportedReason = String(localized: "Requires Apple Silicon (M-series Mac) for on-device text cleanup.")
        } else if hardware.memoryGB < minimumMemoryGB {
            supported = false
            unsupportedReason = String(localized: "Requires at least \(String(minimumMemoryGB)) GB RAM to run two speech models and text cleanup smoothly.")
        } else {
            supported = true
            unsupportedReason = nil
        }

        let primaryID: String
        let secondaryID: String
        let cleanupID: String
        let cleanupMode: TextCleanupMode
        let crossCheck: Bool
        let estRAM: Double

        switch self {
        case .ultraFast:
            primaryID = isHighMem ? "large-v3-turbo" : (hardware.isAppleSilicon ? "small" : "base")
            secondaryID = ""
            cleanupID = ""
            cleanupMode = .off
            crossCheck = false
            estRAM = isHighMem ? 1.7 : (hardware.isAppleSilicon ? 0.9 : 0.4)

        case .balanced:
            if !hardware.isAppleSilicon {
                primaryID = "small"
                secondaryID = ""
                cleanupID = ""
                cleanupMode = .off
                crossCheck = false
                estRAM = 0.9
            } else if !isHighMem {
                // 8 GB Apple Silicon: Whisper Large v3 Turbo solo — strong RU+EN accuracy with ~6 GB left free.
                primaryID = "large-v3-turbo"
                secondaryID = ""
                cleanupID = ""
                cleanupMode = .off
                crossCheck = false
                estRAM = 1.8
            } else {
                // 16 GB+ Apple Silicon: Whisper Turbo + lightweight Qwen 3.5 4B cleanup (~4.8 GB RAM).
                primaryID = "large-v3-turbo"
                secondaryID = ""
                cleanupID = "qwen3.5-4b-4bit"
                cleanupMode = .polish
                crossCheck = false
                estRAM = 4.8
            }

        case .highAccuracy:
            if !isHighMem {
                // 8 GB Apple Silicon: Whisper Turbo + Qwen 3.5 4B with sequential low-RAM eviction (~3.0 GB peak).
                primaryID = "large-v3-turbo"
                secondaryID = ""
                cleanupID = "qwen3.5-4b-4bit"
                cleanupMode = .polish
                crossCheck = false
                estRAM = 3.0
            } else {
                // 16 GB+ Apple Silicon: Whisper Turbo + Gemma 4 E4B (Text) — best single-pass Russian/EN polish.
                primaryID = "large-v3-turbo"
                secondaryID = ""
                cleanupID = "gemma-4-e4b-text-4bit"
                cleanupMode = .polish
                crossCheck = false
                estRAM = 6.5
            }

        case .maximumAccuracy:
            // 16 GB+ Apple Silicon: Whisper Turbo + Gemma 4 E2B → Gemma 4 E4B (Text) cross-check (#1 benchmark winner).
            primaryID = "large-v3-turbo"
            secondaryID = "gemma-4-e2b-q4"
            cleanupID = "gemma-4-e4b-text-4bit"
            cleanupMode = .polish
            crossCheck = true
            estRAM = 10.5
        }

        var required: [String] = [primaryID]
        if crossCheck, !secondaryID.isEmpty, !required.contains(secondaryID) {
            required.append(secondaryID)
        }
        if cleanupMode != .off, !cleanupID.isEmpty, !required.contains(cleanupID) {
            required.append(cleanupID)
        }
        let missing = required.filter { !isDownloaded($0) }

        return ResolvedSpec(
            primaryModelID: primaryID,
            secondaryModelID: secondaryID,
            cleanupModelID: cleanupID,
            cleanupMode: cleanupMode,
            crossCheckEnabled: crossCheck,
            vadTrimSilenceEnabled: true,
            estimatedRAMGB: estRAM,
            minimumMemoryGB: minimumMemoryGB,
            requiresAppleSilicon: requiresAppleSilicon,
            isSupported: supported,
            unsupportedReason: unsupportedReason,
            requiredModelIDs: required,
            missingModelIDs: missing
        )
    }

    static func matching(
        provider: STTProvider,
        localModelID: String,
        secondaryLocalModelID: String,
        cleanupModelID: String,
        cleanupMode: TextCleanupMode,
        crossCheckEnabled: Bool,
        vadTrimSilenceEnabled: Bool,
        hardware: MacHardware = .current,
        isDownloaded: (String) -> Bool
    ) -> LocalRecognitionPreset? {
        guard provider == .local, vadTrimSilenceEnabled else { return nil }
        for preset in Self.allCases {
            let spec = preset.resolve(hardware: hardware, isDownloaded: isDownloaded)
            guard spec.isSupported else { continue }
            guard localModelID == spec.primaryModelID,
                  crossCheckEnabled == spec.crossCheckEnabled else { continue }
            if spec.cleanupMode == .off {
                guard cleanupMode == .off else { continue }
            } else {
                guard cleanupMode != .off, cleanupModelID == spec.cleanupModelID else { continue }
            }
            if spec.crossCheckEnabled && secondaryLocalModelID != spec.secondaryModelID {
                continue
            }
            return preset
        }
        return nil
    }
}

/// One pinned file inside a multi-file model download (e.g. GGUF + mmproj).
struct PinnedModelFile: Hashable, Sendable {
    let fileName: String
    let url: URL
    let expectedBytes: Int64
    let sha256: String
}

/// How a local model is fetched and verified on disk.
enum ModelDownloadSpec: Hashable, Sendable {
    case singleFile(url: URL, fileName: String, expectedBytes: Int64, sha256: String)
    case multiFile(directoryName: String, files: [PinnedModelFile])
    case huggingFaceRepo(directoryName: String, repoID: String, revision: String, estimatedBytes: Int64)

    var storageName: String {
        switch self {
        case .singleFile(_, let fileName, _, _): return fileName
        case .multiFile(let directoryName, _): return directoryName
        case .huggingFaceRepo(let directoryName, _, _, _): return directoryName
        }
    }

    var requiredDiskBytes: Int64 {
        switch self {
        case .singleFile(_, _, let expectedBytes, _): return expectedBytes
        case .multiFile(_, let files): return files.reduce(0) { $0 + $1.expectedBytes }
        case .huggingFaceRepo(_, _, _, let estimatedBytes): return estimatedBytes
        }
    }
}

/// Parses comma- or newline-separated spelling hints entered by the user.
enum CustomWordsParser {
    static func parse(_ raw: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let separators = CharacterSet(charactersIn: ",;\n\r")
        for part in raw.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func promptLine(from raw: String) -> String {
        parse(raw).joined(separator: ", ")
    }

    /// Formats custom words as a properly capitalized and punctuated sentence for Whisper's
    /// `initial_prompt`, preventing Whisper from mimicking an unpunctuated word list and
    /// dropping sentence capitalization/periods.
    static func whisperInitialPrompt(from raw: String, language: String) -> String {
        let line = promptLine(from: raw)
        guard !line.isEmpty else { return "" }
        switch language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ru":
            return "Привет! Используемые термины: \(line)."
        case "uk":
            return "Привіт! Терміни: \(line)."
        case "de":
            return "Hallo! Fachbegriffe: \(line)."
        case "fr":
            return "Bonjour ! Termes clés : \(line)."
        case "es":
            return "¡Hola! Términos clave: \(line)."
        default:
            return "Hello! Key terms: \(line)."
        }
    }
}

/// Maps Frazia language codes ("ru", "en", "auto", …) to human language names for LLM/ASR prompts.
enum LanguageNames {
    static func englishName(for code: String) -> String? {
        switch code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "auto": return nil
        case "ru": return "Russian"
        case "en": return "English"
        case "de": return "German"
        case "fr": return "French"
        case "es": return "Spanish"
        case "it": return "Italian"
        case "pt": return "Portuguese"
        case "pl": return "Polish"
        case "uk": return "Ukrainian"
        case "tr": return "Turkish"
        case "zh": return "Chinese"
        case "ja": return "Japanese"
        case "ko": return "Korean"
        case "nl": return "Dutch"
        default: return nil
        }
    }
}
