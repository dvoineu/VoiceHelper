import AppKit
import Foundation
import CryptoKit

/// Local whisper.cpp (ggml) models: catalog, download with progress, storage
/// under Application Support.
@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    struct LocalModel: Identifiable, Hashable {
        let id: String            // e.g. "base"
        let displayName: String   // e.g. "Base"
        let sizeMB: Int
        let speed: Int            // 1...5
        let accuracy: Int         // 1...5
        let expectedBytes: Int64
        let sha256: String

        var fileName: String { "ggml-\(id).bin" }
        var url: URL {
            URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")!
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
            default: return ""
            }
        }
    }

    struct Row: Identifiable {
        let model: LocalModel
        var isDownloaded: Bool
        var isDownloading: Bool
        var progress: Double
        var error: String? = nil
        var id: String { model.id }
    }

    // Pinned sizes/SHA-256 from Hugging Face ggerganov/whisper.cpp LFS metadata.
    // Update these together when changing model versions.
    let catalog: [LocalModel] = [
        .init(id: "tiny", displayName: "Tiny", sizeMB: 75, speed: 5, accuracy: 1, expectedBytes: 77691713, sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"),
        .init(id: "base", displayName: "Base", sizeMB: 142, speed: 4, accuracy: 2, expectedBytes: 147951465, sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"),
        .init(id: "small", displayName: "Small", sizeMB: 466, speed: 3, accuracy: 3, expectedBytes: 487601967, sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"),
        .init(id: "medium", displayName: "Medium", sizeMB: 1500, speed: 2, accuracy: 4, expectedBytes: 1533763059, sha256: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"),
        .init(id: "large-v3-turbo", displayName: "Large v3 Turbo", sizeMB: 1620, speed: 2, accuracy: 5, expectedBytes: 1624555275, sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"),
    ]

    @Published var rows: [Row] = []

    let directory: URL
    private let configuration: URLSessionConfiguration
    private var activeDownload: URLSessionDownloadTask?
    private var activeSession: URLSession?
    private var activeID: UUID?
    private var activeModelID: String?
    var isDownloading: Bool { activeID != nil }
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
        rows.filter(\.isDownloaded).reduce(0) { $0 + $1.model.sizeMB }
    }

    func orderedRows(for language: String, hardware: MacHardware = .current) -> [Row] {
        let recommendedID = LocalModel.recommended(for: language, hardware: hardware)
        return rows.sorted { lhs, rhs in
            let lhsRecommended = lhs.model.id == recommendedID
            let rhsRecommended = rhs.model.id == recommendedID
            if lhsRecommended != rhsRecommended { return lhsRecommended }
            if lhs.model.accuracy != rhs.model.accuracy {
                return lhs.model.accuracy > rhs.model.accuracy
            }
            return lhs.model.sizeMB > rhs.model.sizeMB
        }
    }

    init(directory: URL? = nil, configuration: URLSessionConfiguration = .default) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceHelper/Models", isDirectory: true)
        self.configuration = configuration
        refresh()
    }

    func refresh() {
        rows = catalog.map { model in
            Row(
                model: model,
                isDownloaded: isDownloaded(model.id),
                isDownloading: false,
                progress: 0
            )
        }
    }

    func path(for model: LocalModel) -> URL {
        directory.appendingPathComponent(model.fileName)
    }

    func isDownloaded(_ id: String) -> Bool {
        guard let model = catalog.first(where: { $0.id == id }),
              let attributes = try? FileManager.default.attributesOfItem(atPath: path(for: model).path),
              let size = attributes[.size] as? NSNumber else { return false }
        return size.int64Value == model.expectedBytes
    }

    func modelPath(for id: String) -> String? {
        guard let model = catalog.first(where: { $0.id == id }) else { return nil }
        let p = path(for: model)
        return isDownloaded(id) ? p.path : nil
    }

    func download(_ model: LocalModel) {
        guard !isDownloaded(model.id), activeID == nil else { return }
        if let availableBytes, availableBytes < model.expectedBytes + 64 * 1024 * 1024 {
            update(model.id) { $0.error = String(localized: "Not enough disk space for this model. Free up space or choose a smaller model.") }
            return
        }
        let id = UUID()
        activeID = id
        activeModelID = model.id
        update(model.id) { $0.isDownloading = true; $0.progress = 0; $0.error = nil }
        let observer = DownloadObserver(model: model, onProgress: { [weak self] fraction in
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
                do {
                    try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                    let destination = self.path(for: model)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
                    } else { try FileManager.default.moveItem(at: temporary, to: destination) }
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 1; $0.isDownloaded = true }
                    completed = true
                } catch {
                    try? FileManager.default.removeItem(at: temporary)
                    self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = error.localizedDescription }
                }
                self.clearDownload()
                if completed {
                    self.onDownloadCompleted?(model.id)
                }
                self.onDownloadEnded?(model.id, completed)
            }
        }, onError: { [weak self] error, session in
            Task { @MainActor in
                defer { session.finishTasksAndInvalidate() }
                guard let self, self.activeID == id else { return }
                self.update(model.id) { $0.isDownloading = false; $0.progress = 0; $0.error = error.localizedDescription }
                self.clearDownload()
                self.onDownloadEnded?(model.id, false)
            }
        })
        let session = URLSession(configuration: configuration, delegate: observer, delegateQueue: nil)
        let task = session.downloadTask(with: model.url)
        activeSession = session
        activeDownload = task
        task.resume()
    }

    func cancelDownload(_ model: LocalModel) {
        guard activeModelID == model.id else { return }
        activeDownload?.cancel()
        activeSession?.invalidateAndCancel()
        clearDownload()
        update(model.id) { $0.isDownloading = false; $0.progress = 0 }
        onDownloadEnded?(model.id, false)
    }

    private func clearDownload() {
        activeID = nil
        activeDownload = nil
        activeSession = nil
        activeModelID = nil
    }

    func delete(_ model: LocalModel) {
        do {
            try FileManager.default.removeItem(at: path(for: model))
            update(model.id) { $0.isDownloaded = false; $0.progress = 0; $0.error = nil }
        } catch { update(model.id) { $0.error = error.localizedDescription } }
    }

    func revealInFinder(_ model: LocalModel) {
        NSWorkspace.shared.activateFileViewerSelecting([path(for: model)])
    }

    func revealDirectoryInFinder() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    private func update(_ id: String, _ mutate: (inout Row) -> Void) {
        guard let index = rows.firstIndex(where: { $0.model.id == id }) else { return }
        mutate(&rows[index])
    }
}

private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let model: ModelStore.LocalModel
    private let onProgress: @Sendable (Double) -> Void
    private let onFinish: @Sendable (URL, URLSession) -> Void
    private let onError: @Sendable (Error, URLSession) -> Void

    init(model: ModelStore.LocalModel,
         onProgress: @escaping @Sendable (Double) -> Void,
         onFinish: @escaping @Sendable (URL, URLSession) -> Void,
         onError: @escaping @Sendable (Error, URLSession) -> Void) {
        self.model = model
        self.onProgress = onProgress
        self.onFinish = onFinish
        self.onError = onError
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode) else {
                let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
                throw DownloadError(String(localized: "Model download failed (HTTP \(code)). Please try again."))
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
            guard (attributes[.size] as? NSNumber)?.int64Value == model.expectedBytes else {
                throw DownloadError(String(localized: "The model download is incomplete. Please download it again."))
            }
            let handle = try FileHandle(forReadingFrom: location)
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
            let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == model.sha256 else {
                throw DownloadError(String(localized: "The downloaded model failed verification. Please download it again."))
            }
            let keep = FileManager.default.temporaryDirectory.appendingPathComponent("voicehelper-\(UUID().uuidString).bin")
            try FileManager.default.moveItem(at: location, to: keep)
            onFinish(keep, session)
        } catch { onError(error, session) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { onError(error, session) }
    }

    private struct DownloadError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
