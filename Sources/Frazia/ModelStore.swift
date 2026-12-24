import AppKit
import Combine
import Foundation

/// Observable UI state and preset download orchestrator for local offline models.
/// Static catalog definitions live in `ModelCatalog`, Hugging Face manifest queries in
/// `HuggingFaceRepoClient`, and verified streaming transfers in `VerifiedFileDownloader`.
@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    static let completionMarkerName = ModelCatalog.completionMarkerName
    typealias LocalModel = ModelCatalog.LocalModel

    struct Row: Identifiable, Equatable {
        let model: LocalModel
        var isDownloaded: Bool
        var isDownloading: Bool
        var progress: Double
        var error: String? = nil
        var id: String { model.id }
    }

    struct DownloadEvent: Equatable, Sendable {
        let modelID: String
        let completed: Bool
        let errorMessage: String?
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

    var whisperCatalog: [LocalModel] { ModelCatalog.whisper }
    var qwenASRCatalog: [LocalModel] { ModelCatalog.qwenASR }
    var gemmaAudioCatalog: [LocalModel] { ModelCatalog.gemmaAudio }
    var cleanupCatalog: [LocalModel] { ModelCatalog.cleanup }
    var catalog: [LocalModel] { ModelCatalog.speech }
    var allModels: [LocalModel] { ModelCatalog.all }

    @Published var rows: [Row] = []
    @Published var cleanupRows: [Row] = []
    @Published private(set) var presetDownload: PresetDownloadState?
    @Published private(set) var presetDownloadErrors: [LocalRecognitionPreset: String] = [:]

    private let downloadEventsSubject = PassthroughSubject<DownloadEvent, Never>()
    /// Emits once when a model download finishes, fails, or is cancelled.
    var downloadEvents: AnyPublisher<DownloadEvent, Never> {
        downloadEventsSubject.eraseToAnyPublisher()
    }

    let directory: URL
    private let configuration: URLSessionConfiguration
    private var activeDownloadTask: Task<Void, Never>?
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
        ModelCatalog.availableBytes(in: directory)
    }

    var totalDownloadedMB: Int {
        allModels.filter { isDownloaded($0.id) }.reduce(0) { $0 + $1.sizeMB }
    }

    var totalDownloadedBytes: Int64 {
        allModels.filter { isDownloaded($0.id) }.reduce(Int64(0)) { $0 + $1.expectedBytes }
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
        let makeRow: (LocalModel) -> Row = { [self] model in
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
        let nextRows = catalog.map(makeRow)
        let nextCleanupRows = cleanupCatalog.map(makeRow)
        if nextRows != rows { rows = nextRows }
        if nextCleanupRows != cleanupRows { cleanupRows = nextCleanupRows }
    }

    // MARK: - Catalog & Disk Queries

    func model(for id: String) -> LocalModel? { ModelCatalog.model(for: id) }
    func path(for model: LocalModel) -> URL { ModelCatalog.path(for: model, in: directory) }
    func isDownloaded(_ id: String) -> Bool { ModelCatalog.isDownloaded(id, in: directory) }
    /// Published installation state for menus and SwiftUI. No filesystem I/O on redraw.
    func isInstalledInSnapshot(_ id: String) -> Bool {
        rows.first { $0.id == id }?.isDownloaded ?? cleanupRows.first { $0.id == id }?.isDownloaded ?? false
    }
    func markMissing(_ id: String) {
        update(id) { $0.isDownloaded = false; $0.progress = 0 }
    }
    func modelPath(for id: String) -> String? { ModelCatalog.modelPath(for: id, in: directory) }
    func gemmaModelPaths(for id: String) -> (model: URL, mmproj: URL)? { ModelCatalog.gemmaModelPaths(for: id, in: directory) }
    func installedRevision(for id: String) -> String? { ModelCatalog.installedRevision(for: id, in: directory) }
    func totalBytes(for modelIDs: [String]) -> Int64 { ModelCatalog.totalBytes(for: modelIDs) }
    static func completionMarkerData(revision: String) -> Data { ModelCatalog.completionMarkerData(revision: revision) }
    static func parseCompletionMarkerRevision(_ content: String) -> String? { ModelCatalog.parseCompletionMarkerRevision(content) }
    static func formatByteCount(_ bytes: Int64) -> String { ModelCatalog.formatByteCount(bytes) }

    func remainingDownloadBytes(for modelIDs: [String]) -> Int64 {
        modelIDs.filter { !isDownloaded($0) }.reduce(Int64(0)) { $0 + (model(for: $1)?.expectedBytes ?? 0) }
    }

    func unusedDownloadedModels(keeping activeModelIDs: Set<String>) -> [LocalModel] {
        allModels.filter { isDownloaded($0.id) && activeModelID != $0.id && !activeModelIDs.contains($0.id) }
    }

    func unusedDownloadedBytes(keeping activeModelIDs: Set<String>) -> Int64 {
        unusedDownloadedModels(keeping: activeModelIDs).reduce(Int64(0)) { $0 + $1.expectedBytes }
    }

    @discardableResult
    func deleteUnusedModels(keeping activeModelIDs: Set<String>) -> Int {
        var removed = 0
        for model in unusedDownloadedModels(keeping: activeModelIDs) {
            delete(model)
            if !isDownloaded(model.id) { removed += 1 }
        }
        return removed
    }

    func speechRows(for engine: LocalASREngineKind, language: String, hardware: MacHardware = .current) -> [Row] {
        engine == .whisper ? orderedRows(for: language, hardware: hardware) : rows.filter { $0.model.engine == engine }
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

    // MARK: - Downloads & Preset Orchestration

    func download(_ model: LocalModel) {
        guard !isDownloaded(model.id), !isDownloading else { return }
        startDownloadNow(model)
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

    func cancelDownload(_ model: LocalModel) {
        guard activeModelID == model.id else { return }
        let task = activeDownloadTask
        clearDownload()
        task?.cancel()
        if presetDownload?.currentModelID == model.id {
            presetDownload = nil
            presetDownloadCompletion = nil
        }
        update(model.id) { $0.isDownloading = false; $0.progress = 0 }
        downloadEventsSubject.send(DownloadEvent(modelID: model.id, completed: false, errorMessage: nil))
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

        let spec = model.spec
        let destination = path(for: model)
        let parentDir = directory
        let config = configuration

        activeDownloadTask = Task { [weak self] in
            do {
                try await VerifiedFileDownloader.downloadModel(
                    spec: spec,
                    destination: destination,
                    parentDirectory: parentDir,
                    configuration: config,
                    availableBytes: { ModelCatalog.availableBytes(in: parentDir) },
                    onProgress: { [weak self] fraction in
                        Task { @MainActor in
                            guard let self, self.activeID == id else { return }
                            self.update(model.id) { $0.progress = fraction }
                        }
                    }
                )
                guard let self, self.activeID == id else { return }
                self.clearDownload()
                self.update(model.id) { $0.isDownloading = false; $0.progress = 1; $0.isDownloaded = true }
                self.finishDownload(modelID: model.id, completed: true, errorMessage: nil)
            } catch where VerifiedFileDownloader.isCancellation(error) {
                guard let self, self.activeID == id else { return }
                self.clearDownload()
                self.update(model.id) { $0.isDownloading = false; $0.progress = 0 }
                self.finishDownload(modelID: model.id, completed: false, errorMessage: nil)
            } catch {
                guard let self, self.activeID == id else { return }
                let message = error.localizedDescription
                self.clearDownload()
                self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = message }
                self.finishDownload(modelID: model.id, completed: false, errorMessage: message)
            }
        }
    }

    private func finishDownload(modelID: String, completed: Bool, errorMessage: String?) {
        clearDownload()
        downloadEventsSubject.send(DownloadEvent(modelID: modelID, completed: completed, errorMessage: errorMessage))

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
        activeModelID = nil
    }

    // MARK: - Deletion & Finder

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
}
