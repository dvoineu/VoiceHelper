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
