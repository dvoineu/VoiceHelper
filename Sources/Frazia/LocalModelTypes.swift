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

/// Preconfigured on-device speech + cleanup modes tuned on real Russian/English benchmarks.
enum LocalRecognitionPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case fast
    case highAccuracy

    struct ResolvedSpec: Equatable, Sendable {
        let primaryModelID: String
        let secondaryModelID: String
        let cleanupModelID: String
        let cleanupMode: TextCleanupMode
        let crossCheckEnabled: Bool
        let vadTrimSilenceEnabled: Bool
        let missingModelIDs: [String]
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fast: return String(localized: "Fast mode")
        case .highAccuracy: return String(localized: "High accuracy")
        }
    }

    var subtitle: String {
        switch self {
        case .fast: return String(localized: "Everyday dictation")
        case .highAccuracy: return String(localized: "Two-model cross-check")
        }
    }

    var detail: String {
        switch self {
        case .fast: return String(localized: "Whisper Turbo + Gemma 4 cleanup")
        case .highAccuracy: return String(localized: "Whisper Turbo + Gemma 4 → Gemma 4")
        }
    }

    var summary: String {
        switch self {
        case .fast:
            return String(localized: "Recognizes with Whisper Large v3 Turbo and cleans punctuation, fillers, and self-corrections with Gemma 4 E4B (Text).")
        case .highAccuracy:
            return String(localized: "Runs Whisper Large v3 Turbo alongside Gemma 4 E2B and combines both transcripts with Gemma 4 E4B (Text) for maximum accuracy.")
        }
    }

    private var primaryCandidates: [String] {
        ["large-v3-turbo"]
    }

    private var secondaryCandidates: [String] {
        switch self {
        case .fast: return []
        case .highAccuracy: return ["gemma-4-e2b-q4", "gemma-4-e4b-q4", "qwen3-asr-1.7b-8bit"]
        }
    }

    private var cleanupCandidates: [String] {
        switch self {
        case .fast: return ["gemma-4-e4b-text-4bit", "qwen3.5-4b-4bit", "qwen3.5-9b-4bit"]
        case .highAccuracy: return ["gemma-4-e4b-text-4bit", "qwen3.5-9b-4bit", "qwen3.5-4b-4bit"]
        }
    }

    func resolve(isDownloaded: (String) -> Bool) -> ResolvedSpec {
        let primary = primaryCandidates.first(where: isDownloaded) ?? primaryCandidates[0]
        let cleanup = cleanupCandidates.first(where: isDownloaded) ?? cleanupCandidates[0]
        let secondary: String
        let crossCheck: Bool
        switch self {
        case .fast:
            secondary = ""
            crossCheck = false
        case .highAccuracy:
            secondary = secondaryCandidates.first(where: isDownloaded) ?? secondaryCandidates[0]
            crossCheck = true
        }

        var missing: [String] = []
        if !isDownloaded(primary) { missing.append(primary) }
        if crossCheck && !isDownloaded(secondary) { missing.append(secondary) }
        if !isDownloaded(cleanup) { missing.append(cleanup) }

        return ResolvedSpec(
            primaryModelID: primary,
            secondaryModelID: secondary,
            cleanupModelID: cleanup,
            cleanupMode: .polish,
            crossCheckEnabled: crossCheck,
            vadTrimSilenceEnabled: true,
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
        isDownloaded: (String) -> Bool
    ) -> LocalRecognitionPreset? {
        guard provider == .local, vadTrimSilenceEnabled, cleanupMode != .off else { return nil }
        for preset in Self.allCases {
            let spec = preset.resolve(isDownloaded: isDownloaded)
            guard localModelID == spec.primaryModelID,
                  cleanupModelID == spec.cleanupModelID,
                  crossCheckEnabled == spec.crossCheckEnabled else { continue }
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
    case huggingFaceRepo(directoryName: String, repoID: String, estimatedBytes: Int64)

    var storageName: String {
        switch self {
        case .singleFile(_, let fileName, _, _): return fileName
        case .multiFile(let directoryName, _): return directoryName
        case .huggingFaceRepo(let directoryName, _, _): return directoryName
        }
    }

    var requiredDiskBytes: Int64 {
        switch self {
        case .singleFile(_, _, let expectedBytes, _): return expectedBytes
        case .multiFile(_, let files): return files.reduce(0) { $0 + $1.expectedBytes }
        case .huggingFaceRepo(_, _, let estimatedBytes): return estimatedBytes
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
