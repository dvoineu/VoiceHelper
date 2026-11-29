import Foundation

/// Pure value-type catalog of local offline models (Whisper GGML, Qwen3-ASR MLX,
/// Gemma 4 Audio GGUF, and MLX text cleanup models) plus disk path, completion marker,
/// and byte-count helpers.
enum ModelCatalog {
    static let completionMarkerName = ".frazia-complete"

    struct LocalModel: Identifiable, Hashable, Sendable {
        let id: String            // e.g. "base", "qwen3-asr-1.7b-8bit", "gemma-4-e4b-q4"
        let displayName: String   // e.g. "Base", "Qwen3-ASR 1.7B"
        let sizeMB: Int
        let speed: Int            // 1...5
        let accuracy: Int         // 1...5
        let engine: LocalASREngineKind?
        let role: LocalModelRole
        let spec: ModelDownloadSpec

        /// Legacy single-file properties preserved for Whisper callers & tests.
        var expectedBytes: Int64 { spec.requiredDiskBytes }
        var sha256: String {
            if case .singleFile(_, _, _, let hash) = spec { return hash }
            return ""
        }
        var fileName: String { spec.storageName }
        var url: URL {
            switch spec {
            case .singleFile(let url, _, _, _): return url
            case .multiFile(_, let files): return files[0].url
            case .huggingFaceRepo(_, let repoID, let revision, _):
                return URL(string: "https://huggingface.co/\(repoID)/tree/\(revision)")!
            }
        }

        static func recommended(for language: String, hardware: MacHardware = .current) -> String {
            ModelRecommendation.make(for: hardware, language: language).modelID
        }

        var summary: String {
            switch id {
            case "tiny": return String(localized: "Fastest, best for clear English")
            case "base": return String(localized: "Fast and light for English")
            case "small": return String(localized: "Balanced for Russian and multilingual speech")
            case "medium": return String(localized: "Higher accuracy, slower on older Macs")
            case "large-v3-turbo": return String(localized: "Highest accuracy for complex speech")
            case "qwen3-asr-0.6b-8bit": return String(localized: "Fast MLX speech model for Russian and English")
            case "qwen3-asr-1.7b-8bit": return String(localized: "High accuracy for Russian and technical English terms")
            case "gemma-4-e2b-q4": return String(localized: "Compact native audio model, fast single-pass transcription")
            case "gemma-4-e4b-q4": return String(localized: "Stronger native audio model with built-in formatting")
            case "gemma-4-e4b-q8": return String(localized: "Full-precision Q8 Gemma 4 audio model for 32 GB+ Macs")
            case "qwen3.5-4b-4bit": return String(localized: "Fast local cleanup for punctuation and terms")
            case "qwen3.5-9b-4bit": return String(localized: "Higher Russian accuracy for cleanup and cross-checking")
            case "qwen3.5-9b-8bit": return String(localized: "Maximum Qwen 3.5 precision for 32 GB+ Macs")
            case "gemma-4-e4b-text-4bit": return String(localized: "Alternative text cleanup model with strong grammar")
            default: return ""
            }
        }
    }

    // Pinned Hugging Face commit revisions so upstream updates to `main` never break
    // SHA-256 checks or introduce incompatible tokenizer/config changes for frozen runtimes.
    private enum PinnedRevision {
        static let whisperGGML = "5359861c739e955e79d9a303bcbc70fb988958b1"
        static let gemma4E2BGGUF = "2a8538c2e2d4687953a86c422c7c623cfd022880"
        static let gemma4E4BGGUF = "8903cb408c7df39cde2ed15fac397e6d7be92951"
        static let qwen3ASR17B = "a8379a2e2f9e313c9292cdf1af4055ab56d50d55"
        static let qwen3ASR06B = "89e96d92ba34aca20b3e29fb10cc284097d1219f"
        static let qwen35_4B_4bit = "32f3e8ecf65426fc3306969496342d504bfa13f3"
        static let qwen35_9B_4bit = "8b2b98c00a6b4d291155e4890773ca8f769aee53"
        static let qwen35_9B_8bit = "16daa4818c54ce5f5436f929d52542eb65bbed9d"
        static let gemma4E4BText4bit = "475b9088d29754a3379866cf5aeb6b41acd313c2"
    }

    // Pinned Whisper GGML sizes/SHA-256 from Hugging Face ggerganov/whisper.cpp LFS metadata.
    static let whisper: [LocalModel] = [
        .init(id: "tiny", displayName: "Tiny", sizeMB: 75, speed: 5, accuracy: 1, engine: .whisper, role: .speech,
              spec: .singleFile(
                  url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(PinnedRevision.whisperGGML)/ggml-tiny.bin")!,
                  fileName: "ggml-tiny.bin",
                  expectedBytes: 77691713,
                  sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"
              )),
        .init(id: "base", displayName: "Base", sizeMB: 142, speed: 4, accuracy: 2, engine: .whisper, role: .speech,
              spec: .singleFile(
                  url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(PinnedRevision.whisperGGML)/ggml-base.bin")!,
                  fileName: "ggml-base.bin",
                  expectedBytes: 147951465,
                  sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
              )),
        .init(id: "small", displayName: "Small", sizeMB: 466, speed: 3, accuracy: 3, engine: .whisper, role: .speech,
              spec: .singleFile(
                  url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(PinnedRevision.whisperGGML)/ggml-small.bin")!,
                  fileName: "ggml-small.bin",
                  expectedBytes: 487601967,
                  sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
              )),
        .init(id: "medium", displayName: "Medium", sizeMB: 1500, speed: 2, accuracy: 4, engine: .whisper, role: .speech,
              spec: .singleFile(
                  url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(PinnedRevision.whisperGGML)/ggml-medium.bin")!,
                  fileName: "ggml-medium.bin",
                  expectedBytes: 1533763059,
                  sha256: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"
              )),
        .init(id: "large-v3-turbo", displayName: "Large v3 Turbo", sizeMB: 1620, speed: 2, accuracy: 5, engine: .whisper, role: .speech,
              spec: .singleFile(
                  url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/\(PinnedRevision.whisperGGML)/ggml-large-v3-turbo.bin")!,
                  fileName: "ggml-large-v3-turbo.bin",
                  expectedBytes: 1624555275,
                  sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"
              )),
    ]

    static let qwenASR: [LocalModel] = [
        .init(id: "qwen3-asr-1.7b-8bit", displayName: "Qwen3-ASR 1.7B", sizeMB: 2200, speed: 4, accuracy: 5, engine: .qwen3ASR, role: .speech,
              spec: .huggingFaceRepo(
                  directoryName: "mlx-qwen3-asr-1.7b-8bit",
                  repoID: "mlx-community/Qwen3-ASR-1.7B-8bit",
                  revision: PinnedRevision.qwen3ASR17B,
                  estimatedBytes: 2_300_000_000
              )),
        .init(id: "qwen3-asr-0.6b-8bit", displayName: "Qwen3-ASR 0.6B", sizeMB: 850, speed: 5, accuracy: 4, engine: .qwen3ASR, role: .speech,
              spec: .huggingFaceRepo(
                  directoryName: "mlx-qwen3-asr-0.6b-8bit",
                  repoID: "mlx-community/Qwen3-ASR-0.6B-8bit",
                  revision: PinnedRevision.qwen3ASR06B,
                  estimatedBytes: 900_000_000
              )),
    ]

    // Pinned Gemma 4 GGUF + mmproj files from ggml-org Hugging Face repos.
    static let gemmaAudio: [LocalModel] = [
        .init(id: "gemma-4-e2b-q4", displayName: "Gemma 4 E2B", sizeMB: 3400, speed: 4, accuracy: 4, engine: .gemma4Audio, role: .speech,
              spec: .multiFile(directoryName: "gemma-4-e2b-q4", files: [
                  PinnedModelFile(
                      fileName: "gemma-4-E2B-it-Q4_0.gguf",
                      url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF/resolve/\(PinnedRevision.gemma4E2BGGUF)/gemma-4-E2B-it-Q4_0.gguf")!,
                      expectedBytes: 2_841_481_184,
                      sha256: "8e30dff3ac4c8434c49a7036fa15564bdbb6044e42bf04550bf1a096ad7e6a52"
                  ),
                  PinnedModelFile(
                      fileName: "mmproj-gemma-4-E2B-it-Q8_0.gguf",
                      url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF/resolve/\(PinnedRevision.gemma4E2BGGUF)/mmproj-gemma-4-E2B-it-Q8_0.gguf")!,
                      expectedBytes: 557_368_096,
                      sha256: "042cc2561806cd3b5cb5efb25cab76911e3100c43cc09d854904f921924b1429"
                  ),
              ])),
        .init(id: "gemma-4-e4b-q4", displayName: "Gemma 4 E4B (Q4)", sizeMB: 5150, speed: 3, accuracy: 5, engine: .gemma4Audio, role: .speech,
              spec: .multiFile(directoryName: "gemma-4-e4b-q4", files: [
                  PinnedModelFile(
                      fileName: "gemma-4-E4B-it-Q4_0.gguf",
                      url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/\(PinnedRevision.gemma4E4BGGUF)/gemma-4-E4B-it-Q4_0.gguf")!,
                      expectedBytes: 4_590_807_392,
                      sha256: "a555b900214b477d8880e7832e0b8925e139b0159640036b09fe472b6f2097f2"
                  ),
                  PinnedModelFile(
                      fileName: "mmproj-gemma-4-E4B-it-Q8_0.gguf",
                      url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/\(PinnedRevision.gemma4E4BGGUF)/mmproj-gemma-4-E4B-it-Q8_0.gguf")!,
                      expectedBytes: 559_874_848,
                      sha256: "9257f21a0f5358204b4a612cff83fad2e56412f4f607f0049331ce60c0cf9d34"
                  ),
              ])),
        .init(id: "gemma-4-e4b-q8", displayName: "Gemma 4 E4B (Q8)", sizeMB: 8590, speed: 2, accuracy: 5, engine: .gemma4Audio, role: .speech,
              spec: .multiFile(directoryName: "gemma-4-e4b-q8", files: [
                  PinnedModelFile(
                      fileName: "gemma-4-E4B-it-Q8_0.gguf",
                      url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/\(PinnedRevision.gemma4E4BGGUF)/gemma-4-E4B-it-Q8_0.gguf")!,
                      expectedBytes: 8_031_237_344,
                      sha256: "49008e7cc7edadf154c8748904a89ee86eb6905d220aac568f6b7b92ca6aa0c6"
                  ),
                  PinnedModelFile(
                      fileName: "mmproj-gemma-4-E4B-it-Q8_0.gguf",
                      url: URL(string: "https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF/resolve/\(PinnedRevision.gemma4E4BGGUF)/mmproj-gemma-4-E4B-it-Q8_0.gguf")!,
                      expectedBytes: 559_874_848,
                      sha256: "9257f21a0f5358204b4a612cff83fad2e56412f4f607f0049331ce60c0cf9d34"
                  ),
              ])),
    ]

    static let cleanup: [LocalModel] = [
        .init(id: "qwen3.5-4b-4bit", displayName: "Qwen 3.5 4B", sizeMB: 2500, speed: 5, accuracy: 4, engine: nil, role: .cleanup,
              spec: .huggingFaceRepo(
                  directoryName: "mlx-qwen3.5-4b-4bit",
                  repoID: "mlx-community/Qwen3.5-4B-MLX-4bit",
                  revision: PinnedRevision.qwen35_4B_4bit,
                  estimatedBytes: 2_600_000_000
              )),
        .init(id: "qwen3.5-9b-4bit", displayName: "Qwen 3.5 9B (4-bit)", sizeMB: 5600, speed: 4, accuracy: 5, engine: nil, role: .cleanup,
              spec: .huggingFaceRepo(
                  directoryName: "mlx-qwen3.5-9b-4bit",
                  repoID: "mlx-community/Qwen3.5-9B-4bit",
                  revision: PinnedRevision.qwen35_9B_4bit,
                  estimatedBytes: 5_800_000_000
              )),
        .init(id: "qwen3.5-9b-8bit", displayName: "Qwen 3.5 9B (8-bit)", sizeMB: 10200, speed: 3, accuracy: 5, engine: nil, role: .cleanup,
              spec: .huggingFaceRepo(
                  directoryName: "mlx-qwen3.5-9b-8bit",
                  repoID: "mlx-community/Qwen3.5-9B-8bit",
                  revision: PinnedRevision.qwen35_9B_8bit,
                  estimatedBytes: 10_600_000_000
              )),
        .init(id: "gemma-4-e4b-text-4bit", displayName: "Gemma 4 E4B (Text)", sizeMB: 4500, speed: 4, accuracy: 5, engine: nil, role: .cleanup,
              spec: .huggingFaceRepo(
                  directoryName: "mlx-gemma-4-e4b-text-4bit",
                  repoID: "mlx-community/gemma-4-e4b-it-4bit",
                  revision: PinnedRevision.gemma4E4BText4bit,
                  estimatedBytes: 4_700_000_000
              )),
    ]

    /// All speech models (Whisper first to keep index 0 == tiny for legacy callers/tests).
    static let speech: [LocalModel] = whisper + qwenASR + gemmaAudio

    static let all: [LocalModel] = speech + cleanup

    static func model(for id: String) -> LocalModel? {
        all.first { $0.id == id }
    }

    static func path(for model: LocalModel, in directory: URL) -> URL {
        switch model.spec {
        case .singleFile(_, let fileName, _, _):
            return directory.appendingPathComponent(fileName)
        case .multiFile(let directoryName, _), .huggingFaceRepo(let directoryName, _, _, _):
            return directory.appendingPathComponent(directoryName, isDirectory: true)
        }
    }

    static func isDownloaded(_ model: LocalModel, in directory: URL) -> Bool {
        let target = path(for: model, in: directory)
        switch model.spec {
        case .singleFile(_, _, let expectedBytes, _):
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
                  let size = attributes[.size] as? NSNumber else { return false }
            return size.int64Value == expectedBytes
        case .multiFile(_, let files):
            for file in files {
                let fileURL = target.appendingPathComponent(file.fileName)
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                      let size = attributes[.size] as? NSNumber,
                      size.int64Value == file.expectedBytes else { return false }
            }
            return true
        case .huggingFaceRepo:
            let marker = target.appendingPathComponent(completionMarkerName)
            let config = target.appendingPathComponent("config.json")
            return FileManager.default.fileExists(atPath: marker.path)
                && FileManager.default.fileExists(atPath: config.path)
        }
    }

    static func isDownloaded(_ id: String, in directory: URL) -> Bool {
        guard let model = model(for: id) else { return false }
        return isDownloaded(model, in: directory)
    }

    static func modelPath(for id: String, in directory: URL) -> String? {
        guard let model = model(for: id), isDownloaded(model, in: directory) else { return nil }
        return path(for: model, in: directory).path
    }

    /// Returns `(modelURL, mmprojURL)` for multi-file GGUF audio models (Gemma 4 E2B/E4B).
    static func gemmaModelPaths(for id: String, in directory: URL) -> (model: URL, mmproj: URL)? {
        guard let model = model(for: id),
              model.engine == .gemma4Audio,
              case .multiFile(_, let files) = model.spec,
              files.count >= 2,
              isDownloaded(model, in: directory) else { return nil }
        let base = path(for: model, in: directory)
        return (
            model: base.appendingPathComponent(files[0].fileName),
            mmproj: base.appendingPathComponent(files[1].fileName)
        )
    }

    static func completionMarkerData(revision: String) -> Data {
        Data("revision=\(revision)\n".utf8)
    }

    static func parseCompletionMarkerRevision(_ content: String) -> String? {
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("revision=") {
                let value = String(line.dropFirst("revision=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    /// Returns the recorded Hugging Face commit SHA from `.frazia-complete` for a downloaded MLX repo,
    /// or `nil` for legacy `"ok\n"` markers or non-repo / missing models.
    static func installedRevision(for id: String, in directory: URL) -> String? {
        guard let model = model(for: id),
              case .huggingFaceRepo = model.spec,
              isDownloaded(model, in: directory) else { return nil }
        let marker = path(for: model, in: directory).appendingPathComponent(completionMarkerName)
        guard let content = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        return parseCompletionMarkerRevision(content)
    }

    static func totalBytes(for modelIDs: [String]) -> Int64 {
        modelIDs.reduce(Int64(0)) { sum, id in
            sum + (model(for: id)?.expectedBytes ?? 0)
        }
    }

    static func availableBytes(in directory: URL) -> Int64? {
        var existing = directory
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            existing.deleteLastPathComponent()
        }
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: existing.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
