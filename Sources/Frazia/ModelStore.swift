import AppKit
import Foundation
import CryptoKit

/// Local offline models (Whisper GGML, Qwen3-ASR MLX, Gemma 4 Audio GGUF, and Qwen 3.5 cleanup MLX):
/// catalog, download with progress and verification, storage under Application Support.
@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    static let completionMarkerName = ".frazia-complete"

    struct LocalModel: Identifiable, Hashable {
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

    struct Row: Identifiable, Equatable {
        let model: LocalModel
        var isDownloaded: Bool
        var isDownloading: Bool
        var progress: Double
        var error: String? = nil
        var id: String { model.id }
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
    let whisperCatalog: [LocalModel] = [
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

    let qwenASRCatalog: [LocalModel] = [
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
    let gemmaAudioCatalog: [LocalModel] = [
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

    let cleanupCatalog: [LocalModel] = [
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
    var catalog: [LocalModel] {
        whisperCatalog + qwenASRCatalog + gemmaAudioCatalog
    }

    var allModels: [LocalModel] {
        catalog + cleanupCatalog
    }

    struct PresetDownloadState: Equatable {
        let preset: LocalRecognitionPreset
        let modelIDs: [String]
        var currentIndex: Int
        var currentModelID: String
        var currentModelName: String
        var totalBytes: Int64
        var completedBytes: Int64
        var currentModelBytes: Int64
        var currentModelProgress: Double

        var stepNumber: Int { currentIndex + 1 }
        var totalSteps: Int { modelIDs.count }

        var overallProgress: Double {
            guard totalBytes > 0 else { return currentModelProgress }
            let downloaded = Double(completedBytes) + currentModelProgress * Double(currentModelBytes)
            return min(1.0, max(0.0, downloaded / Double(totalBytes)))
        }
    }

    @Published var rows: [Row] = []
    @Published var cleanupRows: [Row] = []
    @Published private(set) var presetDownload: PresetDownloadState?
    @Published private(set) var presetDownloadErrors: [LocalRecognitionPreset: String] = [:]

    let directory: URL
    private let configuration: URLSessionConfiguration
    private var activeDownloadTask: Task<Void, Never>?
    private var activeURLTask: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var activeID: UUID?
    private var activeModelID: String?
    private var presetDownloadCompletion: (() -> Void)?
    var isDownloading: Bool { activeID != nil || presetDownload != nil }

    /// Active single-model download that is not part of a preset batch (e.g. started from HUD or dev tools).
    var standaloneDownloadRow: Row? {
        guard presetDownload == nil, let activeModelID else { return nil }
        return (rows + cleanupRows).first { $0.model.id == activeModelID && $0.isDownloading }
    }

    var availableBytes: Int64? {
        var existing = directory
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            existing.deleteLastPathComponent()
        }
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: existing.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    var onDownloadCompleted: ((String) -> Void)?
    var onDownloadEnded: ((String, Bool) -> Void)?

    var totalDownloadedMB: Int {
        allModels.filter { isDownloaded($0.id) }.reduce(0) { $0 + $1.sizeMB }
    }

    var totalDownloadedBytes: Int64 {
        allModels.filter { isDownloaded($0.id) }.reduce(Int64(0)) { $0 + $1.expectedBytes }
    }

    func unusedDownloadedModels(keeping activeModelIDs: Set<String>) -> [LocalModel] {
        allModels.filter { model in
            isDownloaded(model.id)
                && activeModelID != model.id
                && !activeModelIDs.contains(model.id)
        }
    }

    func unusedDownloadedBytes(keeping activeModelIDs: Set<String>) -> Int64 {
        unusedDownloadedModels(keeping: activeModelIDs)
            .reduce(Int64(0)) { $0 + $1.expectedBytes }
    }

    @discardableResult
    func deleteUnusedModels(keeping activeModelIDs: Set<String>) -> Int {
        let targets = unusedDownloadedModels(keeping: activeModelIDs)
        var removed = 0
        for model in targets {
            delete(model)
            if !isDownloaded(model.id) {
                removed += 1
            }
        }
        return removed
    }

    func totalBytes(for modelIDs: [String]) -> Int64 {
        modelIDs.reduce(Int64(0)) { sum, id in
            sum + (model(for: id)?.expectedBytes ?? 0)
        }
    }

    func remainingDownloadBytes(for modelIDs: [String]) -> Int64 {
        modelIDs.filter { !isDownloaded($0) }.reduce(Int64(0)) { sum, id in
            sum + (model(for: id)?.expectedBytes ?? 0)
        }
    }

    static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(0, bytes))
    }

    func downloadPreset(
        _ preset: LocalRecognitionPreset,
        modelIDs: [String],
        onCompleted: @escaping () -> Void
    ) {
        var seen = Set<String>()
        let missing = modelIDs.filter { id in
            seen.insert(id).inserted && !isDownloaded(id) && model(for: id) != nil
        }
        presetDownloadErrors[preset] = nil
        if missing.isEmpty {
            onCompleted()
            return
        }
        guard !isDownloading else { return }

        let neededBytes = totalBytes(for: missing)
        if let availableBytes, availableBytes < neededBytes + 256 * 1024 * 1024 {
            presetDownloadErrors[preset] = String(localized: "Not enough disk space for this mode. Free up space or choose a lighter mode.")
            return
        }

        guard let firstModel = model(for: missing[0]) else { return }
        presetDownloadCompletion = onCompleted
        presetDownload = PresetDownloadState(
            preset: preset,
            modelIDs: missing,
            currentIndex: 0,
            currentModelID: firstModel.id,
            currentModelName: firstModel.displayName,
            totalBytes: neededBytes,
            completedBytes: 0,
            currentModelBytes: firstModel.expectedBytes,
            currentModelProgress: 0
        )
        startDownloadNow(firstModel)
    }

    func cancelPresetDownload() {
        guard let currentID = presetDownload?.currentModelID,
              let currentModel = model(for: currentID) else {
            presetDownload = nil
            presetDownloadCompletion = nil
            return
        }
        presetDownload = nil
        presetDownloadCompletion = nil
        cancelDownload(currentModel)
    }

    func model(for id: String) -> LocalModel? {
        allModels.first { $0.id == id }
    }

    func speechRows(for engine: LocalASREngineKind, language: String, hardware: MacHardware = .current) -> [Row] {
        if engine == .whisper {
            return orderedRows(for: language, hardware: hardware)
        }
        return rows.filter { $0.model.engine == engine }
    }

    /// Preserves the Whisper ordering expected by onboarding and existing tests.
    func orderedRows(for language: String, hardware: MacHardware = .current) -> [Row] {
        let recommendedID = LocalModel.recommended(for: language, hardware: hardware)
        return rows.filter { $0.model.engine == .whisper }.sorted { lhs, rhs in
            let lhsRecommended = lhs.model.id == recommendedID
            let rhsRecommended = rhs.model.id == recommendedID
            if lhsRecommended != rhsRecommended { return lhsRecommended }
            if lhs.model.accuracy != rhs.model.accuracy {
                return lhs.model.accuracy > rhs.model.accuracy
            }
            return lhs.model.sizeMB > rhs.model.sizeMB
        }
    }

    var downloadedSpeechModels: [LocalModel] {
        catalog.filter { isDownloaded($0.id) }
    }

    init(directory: URL? = nil, configuration: URLSessionConfiguration = .default) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceHelper/Models", isDirectory: true)
        self.configuration = configuration
        refresh()
    }

    func refresh() {
        let existingByID = Dictionary(uniqueKeysWithValues: (rows + cleanupRows).map { ($0.id, $0) })
        let nextRows = catalog.map { model -> Row in
            let downloaded = isDownloaded(model.id)
            let downloading = activeModelID == model.id
            let previous = existingByID[model.id]
            return Row(
                model: model,
                isDownloaded: downloaded,
                isDownloading: downloading,
                progress: downloading ? (previous?.progress ?? 0) : (downloaded ? 1 : 0),
                error: (downloading || downloaded) ? nil : previous?.error
            )
        }
        let nextCleanupRows = cleanupCatalog.map { model -> Row in
            let downloaded = isDownloaded(model.id)
            let downloading = activeModelID == model.id
            let previous = existingByID[model.id]
            return Row(
                model: model,
                isDownloaded: downloaded,
                isDownloading: downloading,
                progress: downloading ? (previous?.progress ?? 0) : (downloaded ? 1 : 0),
                error: (downloading || downloaded) ? nil : previous?.error
            )
        }
        if nextRows != rows { rows = nextRows }
        if nextCleanupRows != cleanupRows { cleanupRows = nextCleanupRows }
    }

    func path(for model: LocalModel) -> URL {
        switch model.spec {
        case .singleFile(_, let fileName, _, _):
            return directory.appendingPathComponent(fileName)
        case .multiFile(let directoryName, _), .huggingFaceRepo(let directoryName, _, _, _):
            return directory.appendingPathComponent(directoryName, isDirectory: true)
        }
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
    func installedRevision(for id: String) -> String? {
        guard let model = model(for: id),
              case .huggingFaceRepo = model.spec,
              isDownloaded(id) else { return nil }
        let marker = path(for: model).appendingPathComponent(Self.completionMarkerName)
        guard let content = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        return Self.parseCompletionMarkerRevision(content)
    }

    func isDownloaded(_ id: String) -> Bool {
        guard let model = model(for: id) else { return false }
        let target = path(for: model)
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
            let marker = target.appendingPathComponent(Self.completionMarkerName)
            let config = target.appendingPathComponent("config.json")
            return FileManager.default.fileExists(atPath: marker.path)
                && FileManager.default.fileExists(atPath: config.path)
        }
    }

    func modelPath(for id: String) -> String? {
        guard let model = model(for: id), isDownloaded(id) else { return nil }
        return path(for: model).path
    }

    /// Returns `(modelURL, mmprojURL)` for multi-file GGUF audio models (Gemma 4 E2B/E4B).
    func gemmaModelPaths(for id: String) -> (model: URL, mmproj: URL)? {
        guard let model = model(for: id),
              model.engine == .gemma4Audio,
              case .multiFile(_, let files) = model.spec,
              files.count >= 2,
              isDownloaded(id) else { return nil }
        let base = path(for: model)
        return (
            model: base.appendingPathComponent(files[0].fileName),
            mmproj: base.appendingPathComponent(files[1].fileName)
        )
    }

    func download(_ model: LocalModel) {
        guard !isDownloaded(model.id), !isDownloading else { return }
        startDownloadNow(model)
    }

    private func startDownloadNow(_ model: LocalModel) {
        guard !isDownloaded(model.id), activeID == nil else { return }
        if let availableBytes, availableBytes < model.spec.requiredDiskBytes + 128 * 1024 * 1024 {
            let message = String(localized: "Not enough disk space for this model. Free up space or choose a smaller model.")
            update(model.id) { $0.error = message }
            failPresetDownloadIfMatching(modelID: model.id, errorMessage: message)
            return
        }
        let id = UUID()
        activeID = id
        activeModelID = model.id
        update(model.id) { $0.isDownloading = true; $0.progress = 0; $0.error = nil }

        switch model.spec {
        case .singleFile(let url, _, let expectedBytes, let sha256):
            startSingleFileDownload(id: id, model: model, url: url, expectedBytes: expectedBytes, sha256: sha256)
        case .multiFile(_, let files):
            startMultiFileDownload(id: id, model: model, files: files)
        case .huggingFaceRepo(_, let repoID, let revision, _):
            startHuggingFaceRepoDownload(id: id, model: model, repoID: repoID, revision: revision)
        }
    }

    private func startSingleFileDownload(id: UUID, model: LocalModel, url: URL, expectedBytes: Int64, sha256: String) {
        let observer = DownloadObserver(expectedBytes: expectedBytes, sha256: sha256, onProgress: { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.activeID == id else { return }
                self.update(model.id) { $0.progress = fraction }
            }
        }, onFinish: { [weak self] temporary, session in
            Task { @MainActor in
                defer { session.finishTasksAndInvalidate() }
                guard let self, self.activeID == id else {
                    try? FileManager.default.removeItem(at: temporary)
                    return
                }
                var completed = false
                var errorMessage: String? = nil
                do {
                    try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                    let destination = self.path(for: model)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
                    } else {
                        try FileManager.default.moveItem(at: temporary, to: destination)
                    }
                    self.clearDownload()
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 1; $0.isDownloaded = true }
                    completed = true
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    errorMessage = error.localizedDescription
                    self.clearDownload()
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = error.localizedDescription }
                }
                self.finishDownload(modelID: model.id, completed: completed, errorMessage: errorMessage)
            }
        }, onError: { [weak self] error, session in
            Task { @MainActor in
                defer { session.finishTasksAndInvalidate() }
                guard let self, self.activeID == id else { return }
                self.clearDownload()
                self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = error.localizedDescription }
                self.finishDownload(modelID: model.id, completed: false, errorMessage: error.localizedDescription)
            }
        })
        let session = URLSession(configuration: configuration, delegate: observer, delegateQueue: nil)
        let task = session.downloadTask(with: url)
        activeSession = session
        activeURLTask = task
        task.resume()
    }

    private func startMultiFileDownload(id: UUID, model: LocalModel, files: [PinnedModelFile]) {
        let config = configuration
        let destDir = path(for: model)
        let parentDir = directory
        activeDownloadTask = Task { [weak self] in
            let stageDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("frazia-stage-\(UUID().uuidString)", isDirectory: true)
            var completed = false
            do {
                try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
                let totalBytes = max(Int64(1), files.reduce(0) { $0 + $1.expectedBytes })
                var completedBytes: Int64 = 0

                for file in files {
                    try Task.checkCancellation()
                    let downloaded = try await self?.downloadVerifiedFile(
                        from: file.url,
                        expectedBytes: file.expectedBytes,
                        sha256: file.sha256,
                        configuration: config,
                        id: id,
                        onBytesWritten: { [weak self] written in
                            let fraction = min(1.0, Double(completedBytes + written) / Double(totalBytes))
                            Task { @MainActor in
                                guard let self, self.activeID == id else { return }
                                self.update(model.id) { $0.progress = fraction }
                            }
                        }
                    )
                    guard let downloaded else { throw CancellationError() }
                    let targetFile = stageDir.appendingPathComponent(file.fileName)
                    try FileManager.default.moveItem(at: downloaded, to: targetFile)
                    completedBytes += file.expectedBytes
                    let fraction = min(1.0, Double(completedBytes) / Double(totalBytes))
                    await MainActor.run {
                        guard let self, self.activeID == id else { return }
                        self.update(model.id) { $0.progress = fraction }
                    }
                }

                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destDir.path) {
                    try FileManager.default.removeItem(at: destDir)
                }
                try FileManager.default.moveItem(at: stageDir, to: destDir)
                completed = true
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stageDir)
                await MainActor.run {
                    guard let self, self.activeID == id else { return }
                    self.clearDownload()
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 0 }
                    self.finishDownload(modelID: model.id, completed: false, errorMessage: nil)
                }
                return
            } catch {
                try? FileManager.default.removeItem(at: stageDir)
                await MainActor.run {
                    guard let self, self.activeID == id else { return }
                    self.clearDownload()
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = error.localizedDescription }
                    self.finishDownload(modelID: model.id, completed: false, errorMessage: error.localizedDescription)
                }
                return
            }

            await MainActor.run {
                guard let self, self.activeID == id else { return }
                self.clearDownload()
                self.update(model.id) { $0.isDownloading = false; $0.progress = 1; $0.isDownloaded = completed }
                self.finishDownload(modelID: model.id, completed: completed, errorMessage: nil)
            }
        }
    }

    private func startHuggingFaceRepoDownload(id: UUID, model: LocalModel, repoID: String, revision: String) {
        let config = configuration
        let destDir = path(for: model)
        let parentDir = directory
        activeDownloadTask = Task { [weak self] in
            let stageDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("frazia-hf-\(UUID().uuidString)", isDirectory: true)
            var completed = false
            do {
                let files = try await HuggingFaceRepoClient.listRequiredFiles(
                    repoID: repoID,
                    revision: revision,
                    configuration: config
                )
                try Task.checkCancellation()

                let totalBytes = max(Int64(1), files.reduce(0) { $0 + max($1.size, 0) })
                let free = await MainActor.run { self?.availableBytes }
                if let free, free < totalBytes + 128 * 1024 * 1024 {
                    throw DownloadError(String(localized: "Not enough disk space for this model. Free up space or choose a smaller model."))
                }

                try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
                var completedBytes: Int64 = 0

                for file in files {
                    try Task.checkCancellation()
                    let downloaded = try await self?.downloadVerifiedFile(
                        from: file.url,
                        expectedBytes: file.size > 0 ? file.size : nil,
                        sha256: file.sha256,
                        gitBlobSHA1: file.gitBlobSHA1,
                        configuration: config,
                        id: id,
                        onBytesWritten: { [weak self] written in
                            let fraction = min(1.0, Double(completedBytes + written) / Double(totalBytes))
                            Task { @MainActor in
                                guard let self, self.activeID == id else { return }
                                self.update(model.id) { $0.progress = fraction }
                            }
                        }
                    )
                    guard let downloaded else { throw CancellationError() }
                    let targetFile = stageDir.appendingPathComponent(file.relativePath)
                    try FileManager.default.createDirectory(
                        at: targetFile.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try FileManager.default.moveItem(at: downloaded, to: targetFile)
                    completedBytes += max(file.size, 0)
                    let fraction = min(1.0, Double(completedBytes) / Double(totalBytes))
                    await MainActor.run {
                        guard let self, self.activeID == id else { return }
                        self.update(model.id) { $0.progress = fraction }
                    }
                }

                try Task.checkCancellation()
                let marker = stageDir.appendingPathComponent(Self.completionMarkerName)
                try Self.completionMarkerData(revision: revision).write(to: marker, options: .atomic)

                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destDir.path) {
                    try FileManager.default.removeItem(at: destDir)
                }
                try FileManager.default.moveItem(at: stageDir, to: destDir)
                completed = true
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: stageDir)
                await MainActor.run {
                    guard let self, self.activeID == id else { return }
                    self.clearDownload()
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 0 }
                    self.finishDownload(modelID: model.id, completed: false, errorMessage: nil)
                }
                return
            } catch {
                try? FileManager.default.removeItem(at: stageDir)
                await MainActor.run {
                    guard let self, self.activeID == id else { return }
                    self.clearDownload()
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = error.localizedDescription }
                    self.finishDownload(modelID: model.id, completed: false, errorMessage: error.localizedDescription)
                }
                return
            }

            await MainActor.run {
                guard let self, self.activeID == id else { return }
                self.clearDownload()
                self.update(model.id) { $0.isDownloading = false; $0.progress = 1; $0.isDownloaded = completed }
                self.finishDownload(modelID: model.id, completed: completed, errorMessage: nil)
            }
        }
    }

    private func downloadVerifiedFile(
        from url: URL,
        expectedBytes: Int64?,
        sha256: String?,
        gitBlobSHA1: String? = nil,
        configuration: URLSessionConfiguration,
        id: UUID,
        onBytesWritten: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let observer = DownloadObserver(
                    expectedBytes: expectedBytes,
                    sha256: sha256,
                    gitBlobSHA1: gitBlobSHA1,
                    onProgress: { _ in },
                    onBytesWritten: onBytesWritten,
                    onFinish: { temporary, session in
                        session.finishTasksAndInvalidate()
                        continuation.resume(returning: temporary)
                    },
                    onError: { error, session in
                        session.finishTasksAndInvalidate()
                        continuation.resume(throwing: error)
                    }
                )
                let session = URLSession(configuration: configuration, delegate: observer, delegateQueue: nil)
                let task = session.downloadTask(with: url)
                Task { @MainActor [weak self] in
                    guard let self, self.activeID == id else {
                        task.cancel()
                        session.invalidateAndCancel()
                        return
                    }
                    self.activeSession = session
                    self.activeURLTask = task
                }
                task.resume()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeID == id else { return }
                self.activeURLTask?.cancel()
                self.activeSession?.invalidateAndCancel()
            }
        }
    }

    func cancelDownload(_ model: LocalModel) {
        guard activeModelID == model.id else { return }
        activeDownloadTask?.cancel()
        activeURLTask?.cancel()
        activeSession?.invalidateAndCancel()
        if presetDownload?.currentModelID == model.id {
            presetDownload = nil
            presetDownloadCompletion = nil
        }
        clearDownload()
        update(model.id) { $0.isDownloading = false; $0.progress = 0 }
        onDownloadEnded?(model.id, false)
    }

    private func finishDownload(modelID: String, completed: Bool, errorMessage: String?) {
        clearDownload()
        if completed { onDownloadCompleted?(modelID) }
        onDownloadEnded?(modelID, completed)

        guard var batch = presetDownload, batch.currentModelID == modelID else { return }
        if !completed {
            presetDownload = nil
            presetDownloadCompletion = nil
            if let errorMessage {
                presetDownloadErrors[batch.preset] = errorMessage
            }
            return
        }

        batch.completedBytes += batch.currentModelBytes
        batch.currentIndex += 1
        while batch.currentIndex < batch.modelIDs.count, isDownloaded(batch.modelIDs[batch.currentIndex]) {
            batch.completedBytes += model(for: batch.modelIDs[batch.currentIndex])?.expectedBytes ?? 0
            batch.currentIndex += 1
        }

        if batch.currentIndex < batch.modelIDs.count,
           let nextModel = model(for: batch.modelIDs[batch.currentIndex]) {
            batch.currentModelID = nextModel.id
            batch.currentModelName = nextModel.displayName
            batch.currentModelBytes = nextModel.expectedBytes
            batch.currentModelProgress = 0
            presetDownload = batch
            startDownloadNow(nextModel)
        } else {
            let completion = presetDownloadCompletion
            presetDownload = nil
            presetDownloadCompletion = nil
            completion?()
        }
    }

    private func failPresetDownloadIfMatching(modelID: String, errorMessage: String) {
        guard let batch = presetDownload, batch.currentModelID == modelID else { return }
        presetDownload = nil
        presetDownloadCompletion = nil
        presetDownloadErrors[batch.preset] = errorMessage
    }

    private func clearDownload() {
        activeID = nil
        activeDownloadTask = nil
        activeURLTask = nil
        activeSession = nil
        activeModelID = nil
    }

    func delete(_ model: LocalModel) {
        do {
            try FileManager.default.removeItem(at: path(for: model))
            update(model.id) { $0.isDownloaded = false; $0.progress = 0; $0.error = nil }
        } catch {
            update(model.id) { $0.error = error.localizedDescription }
        }
    }

    func revealInFinder(_ model: LocalModel) {
        NSWorkspace.shared.activateFileViewerSelecting([path(for: model)])
    }

    func revealDirectoryInFinder() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    private func update(_ id: String, _ mutate: (inout Row) -> Void) {
        if let index = rows.firstIndex(where: { $0.model.id == id }) {
            mutate(&rows[index])
            if presetDownload?.currentModelID == id {
                presetDownload?.currentModelProgress = rows[index].progress
            }
            return
        }
        if let index = cleanupRows.firstIndex(where: { $0.model.id == id }) {
            mutate(&cleanupRows[index])
            if presetDownload?.currentModelID == id {
                presetDownload?.currentModelProgress = cleanupRows[index].progress
            }
        }
    }

    private struct DownloadError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}

/// Fetches the manifest of required weights & tokenizer files for an MLX Hugging Face repo.
enum HuggingFaceRepoClient {
    struct RepoFile: Sendable, Equatable {
        let relativePath: String
        let url: URL
        let size: Int64
        let sha256: String?
        let gitBlobSHA1: String?
    }

    private struct APIResponse: Decodable {
        struct Sibling: Decodable {
            struct LFS: Decodable {
                let sha256: String?
                let size: Int64?
            }
            let rfilename: String
            let size: Int64?
            let blobId: String?
            let lfs: LFS?
        }
        let siblings: [Sibling]
    }

    static func isCommitSHA(_ revision: String) -> Bool {
        revision.count == 40 && revision.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
        }
    }

    static func shouldDownload(filename: String) -> Bool {
        let lower = filename.lowercased()
        if lower.hasPrefix(".") || lower.contains("/.") { return false }
        if lower == "readme.md" || lower == "license" || lower.hasSuffix(".md") { return false }
        let allowedExtensions = ["safetensors", "json", "txt", "jinja", "tiktoken", "model", "spm"]
        if let ext = lower.split(separator: ".").last.map(String.init), allowedExtensions.contains(ext) {
            return true
        }
        return false
    }

    static func listRequiredFiles(
        repoID: String,
        revision: String,
        configuration: URLSessionConfiguration
    ) async throws -> [RepoFile] {
        guard !revision.isEmpty,
              !revision.contains("/"),
              !revision.contains("?"),
              !revision.contains("#"),
              let apiURL = URL(string: "https://huggingface.co/api/models/\(repoID)/revision/\(revision)?blobs=true") else {
            throw NSError(
                domain: "Frazia.HuggingFace",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid repository reference: \(repoID)@\(revision)"]
            )
        }
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 30
        if let token = ProcessInfo.processInfo.environment["HF_TOKEN"], !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(
                domain: "Frazia.HuggingFace",
                code: code,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Model download failed (HTTP \(code)). Please try again.")]
            )
        }
        let decoded = try JSONDecoder().decode(APIResponse.self, from: data)
        var result: [RepoFile] = []
        for sibling in decoded.siblings where shouldDownload(filename: sibling.rfilename) {
            let encoded = sibling.rfilename
                .split(separator: "/")
                .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
                .joined(separator: "/")
            guard let url = URL(string: "https://huggingface.co/\(repoID)/resolve/\(revision)/\(encoded)") else { continue }
            result.append(RepoFile(
                relativePath: sibling.rfilename,
                url: url,
                size: sibling.lfs?.size ?? sibling.size ?? 0,
                sha256: sibling.lfs?.sha256,
                // For LFS files, `blobId` hashes the LFS pointer file rather than the payload;
                // use `sha256` for LFS weights and Git blob SHA-1 (`blobId`) for non-LFS configs/tokenizers.
                gitBlobSHA1: sibling.lfs == nil ? sibling.blobId : nil
            ))
        }
        guard result.contains(where: { $0.relativePath == "config.json" }),
              result.contains(where: { $0.relativePath.hasSuffix(".safetensors") }) else {
            throw NSError(
                domain: "Frazia.HuggingFace",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "The model repository is missing required weight files.")]
            )
        }
        return result
    }
}

private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: Int64?
    private let sha256: String?
    private let gitBlobSHA1: String?
    private let onProgress: @Sendable (Double) -> Void
    private let onBytesWritten: (@Sendable (Int64) -> Void)?
    private let onFinish: @Sendable (URL, URLSession) -> Void
    private let onError: @Sendable (Error, URLSession) -> Void
    private let lock = NSLock()
    private var completed = false

    init(expectedBytes: Int64?,
         sha256: String?,
         gitBlobSHA1: String? = nil,
         onProgress: @escaping @Sendable (Double) -> Void,
         onBytesWritten: (@Sendable (Int64) -> Void)? = nil,
         onFinish: @escaping @Sendable (URL, URLSession) -> Void,
         onError: @escaping @Sendable (Error, URLSession) -> Void) {
        self.expectedBytes = expectedBytes
        self.sha256 = sha256
        self.gitBlobSHA1 = gitBlobSHA1
        self.onProgress = onProgress
        self.onBytesWritten = onBytesWritten
        self.onFinish = onFinish
        self.onError = onError
    }

    static func computeGitBlobSHA1(fileURL: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(size)\0".utf8))
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func claimCompletion() -> Bool {
        lock.withLock {
            if completed { return false }
            completed = true
            return true
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onBytesWritten?(totalBytesWritten)
        let denom = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (expectedBytes ?? 0)
        guard denom > 0 else { return }
        onProgress(min(1.0, Double(totalBytesWritten) / Double(denom)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode) else {
                let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
                throw DownloadError(String(localized: "Model download failed (HTTP \(code)). Please try again."))
            }
            if let expectedBytes, expectedBytes > 0 {
                let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
                guard (attributes[.size] as? NSNumber)?.int64Value == expectedBytes else {
                    throw DownloadError(String(localized: "The model download is incomplete. Please download it again."))
                }
            }
            if let sha256, !sha256.isEmpty {
                let handle = try FileHandle(forReadingFrom: location)
                defer { try? handle.close() }
                var hash = SHA256()
                while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
                let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
                guard actual == sha256 else {
                    throw DownloadError(String(localized: "The downloaded model failed verification. Please download it again."))
                }
            } else if let gitBlobSHA1, !gitBlobSHA1.isEmpty {
                let actual = try Self.computeGitBlobSHA1(fileURL: location)
                guard actual == gitBlobSHA1.lowercased() else {
                    throw DownloadError(String(localized: "The downloaded model failed verification. Please download it again."))
                }
            }
            let keep = FileManager.default.temporaryDirectory.appendingPathComponent("frazia-\(UUID().uuidString).tmp")
            try FileManager.default.moveItem(at: location, to: keep)
            guard claimCompletion() else {
                try? FileManager.default.removeItem(at: keep)
                return
            }
            onFinish(keep, session)
        } catch {
            guard claimCompletion() else { return }
            onError(error, session)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, claimCompletion() else { return }
        onError(error, session)
    }

    private struct DownloadError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
