import CryptoKit
import Foundation

/// Thread-safe handle binding an active `URLSessionDownloadTask` before `task.resume()` so
/// cancellation racing with startup always cancels and invalidates the underlying transfer.
final class ActiveTransferHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var session: URLSession?
    private var task: URLSessionDownloadTask?

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    /// Atomically binds `(session, task)` prior to `task.resume()`. Returns `false` if already cancelled.
    func bind(session: URLSession, task: URLSessionDownloadTask) -> Bool {
        lock.withLock {
            if cancelled { return false }
            self.session = session
            self.task = task
            return true
        }
    }

    func clear() {
        lock.withLock {
            task = nil
            session = nil
        }
    }

    func cancel() {
        let pair: (URLSession?, URLSessionDownloadTask?) = lock.withLock {
            cancelled = true
            let current = (session, task)
            session = nil
            task = nil
            return current
        }
        pair.1?.cancel()
        pair.0?.invalidateAndCancel()
    }
}

/// Unified, cancellation-safe downloader with cryptographic verification (SHA-256 for pinned/LFS
/// files, Git blob SHA-1 for non-LFS repo files) and atomic staging directory replacement.
enum VerifiedFileDownloader {
    struct DownloadError: LocalizedError, Sendable {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Downloads, verifies, and atomically installs any `ModelDownloadSpec` (`singleFile`,
    /// `multiFile`, or `huggingFaceRepo`) into `destination`.
    static func downloadModel(
        spec: ModelDownloadSpec,
        destination: URL,
        parentDirectory: URL,
        configuration: URLSessionConfiguration,
        availableBytes: @Sendable () -> Int64?,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        switch spec {
        case .singleFile(let url, _, let expectedBytes, let sha256):
            let tempFile = try await downloadVerifiedFile(
                from: url,
                expectedBytes: expectedBytes,
                sha256: sha256,
                gitBlobSHA1: nil,
                configuration: configuration,
                onBytesWritten: { written in
                    guard expectedBytes > 0 else { return }
                    onProgress(min(1.0, Double(written) / Double(expectedBytes)))
                }
            )
            var moved = false
            defer { if !moved { try? FileManager.default.removeItem(at: tempFile) } }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempFile)
            } else {
                try FileManager.default.moveItem(at: tempFile, to: destination)
            }
            moved = true
            onProgress(1.0)

        case .multiFile(_, let files):
            let stageDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("frazia-stage-\(UUID().uuidString)", isDirectory: true)
            var movedStage = false
            defer { if !movedStage { try? FileManager.default.removeItem(at: stageDir) } }

            try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let totalBytes = max(Int64(1), files.reduce(0) { $0 + $1.expectedBytes })
            var completedBytes: Int64 = 0

            for file in files {
                try Task.checkCancellation()
                let baseBytes = completedBytes
                let tempFile = try await downloadVerifiedFile(
                    from: file.url,
                    expectedBytes: file.expectedBytes,
                    sha256: file.sha256,
                    gitBlobSHA1: nil,
                    configuration: configuration,
                    onBytesWritten: { written in
                        onProgress(min(1.0, Double(baseBytes + written) / Double(totalBytes)))
                    }
                )
                var movedFile = false
                defer { if !movedFile { try? FileManager.default.removeItem(at: tempFile) } }
                let targetFile = stageDir.appendingPathComponent(file.fileName)
                try FileManager.default.moveItem(at: tempFile, to: targetFile)
                movedFile = true
                completedBytes += file.expectedBytes
                onProgress(min(1.0, Double(completedBytes) / Double(totalBytes)))
            }

            try Task.checkCancellation()
            try installStagedDirectory(stageDir, to: destination, parentDirectory: parentDirectory)
            movedStage = true
            onProgress(1.0)

        case .huggingFaceRepo(_, let repoID, let revision, _):
            let files = try await HuggingFaceRepoClient.listRequiredFiles(
                repoID: repoID,
                revision: revision,
                configuration: configuration
            )
            try Task.checkCancellation()

            let totalBytes = max(Int64(1), files.reduce(0) { $0 + max($1.size, 0) })
            if let free = availableBytes(), free < totalBytes + 128 * 1024 * 1024 {
                throw DownloadError(String(localized: "Not enough disk space for this model. Free up space or choose a smaller model."))
            }

            let stageDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("frazia-hf-\(UUID().uuidString)", isDirectory: true)
            var movedStage = false
            defer { if !movedStage { try? FileManager.default.removeItem(at: stageDir) } }

            try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
            var completedBytes: Int64 = 0

            for file in files {
                try Task.checkCancellation()
                let baseBytes = completedBytes
                let tempFile = try await downloadVerifiedFile(
                    from: file.url,
                    expectedBytes: file.size > 0 ? file.size : nil,
                    sha256: file.sha256,
                    gitBlobSHA1: file.gitBlobSHA1,
                    configuration: configuration,
                    onBytesWritten: { written in
                        onProgress(min(1.0, Double(baseBytes + written) / Double(totalBytes)))
                    }
                )
                var movedFile = false
                defer { if !movedFile { try? FileManager.default.removeItem(at: tempFile) } }
                let targetFile = stageDir.appendingPathComponent(file.relativePath)
                try FileManager.default.createDirectory(
                    at: targetFile.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try FileManager.default.moveItem(at: tempFile, to: targetFile)
                movedFile = true
                completedBytes += max(file.size, 0)
                onProgress(min(1.0, Double(completedBytes) / Double(totalBytes)))
            }

            try Task.checkCancellation()
            let marker = stageDir.appendingPathComponent(ModelCatalog.completionMarkerName)
            try ModelCatalog.completionMarkerData(revision: revision).write(to: marker, options: .atomic)
            try installStagedDirectory(stageDir, to: destination, parentDirectory: parentDirectory)
            movedStage = true
            onProgress(1.0)
        }
    }

    static func downloadVerifiedFile(
        from url: URL,
        expectedBytes: Int64?,
        sha256: String?,
        gitBlobSHA1: String? = nil,
        configuration: URLSessionConfiguration,
        onBytesWritten: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let handle = ActiveTransferHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let observer = DownloadObserver(
                    expectedBytes: expectedBytes,
                    sha256: sha256,
                    gitBlobSHA1: gitBlobSHA1,
                    onBytesWritten: onBytesWritten,
                    onFinish: { temporary, session in
                        handle.clear()
                        session.finishTasksAndInvalidate()
                        continuation.resume(returning: temporary)
                    },
                    onError: { error, session in
                        handle.clear()
                        session.finishTasksAndInvalidate()
                        if handle.isCancelled || isCancellation(error) {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                )
                let session = URLSession(configuration: configuration, delegate: observer, delegateQueue: nil)
                let task = session.downloadTask(with: url)
                // Bind synchronously BEFORE `task.resume()` to eliminate the instant-cancel race.
                if handle.bind(session: session, task: task) {
                    task.resume()
                } else {
                    task.cancel()
                    session.invalidateAndCancel()
                    if observer.claimCompletion() {
                        continuation.resume(throwing: CancellationError())
                    }
                }
            }
        } onCancel: {
            handle.cancel()
        }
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

    private static func installStagedDirectory(
        _ stageDir: URL,
        to destination: URL,
        parentDirectory: URL
    ) throws {
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: stageDir, to: destination)
    }
}

private final class DownloadObserver: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let expectedBytes: Int64?
    private let sha256: String?
    private let gitBlobSHA1: String?
    private let onBytesWritten: @Sendable (Int64) -> Void
    private let onFinish: @Sendable (URL, URLSession) -> Void
    private let onError: @Sendable (Error, URLSession) -> Void
    private let lock = NSLock()
    private var completed = false

    init(
        expectedBytes: Int64?,
        sha256: String?,
        gitBlobSHA1: String?,
        onBytesWritten: @escaping @Sendable (Int64) -> Void,
        onFinish: @escaping @Sendable (URL, URLSession) -> Void,
        onError: @escaping @Sendable (Error, URLSession) -> Void
    ) {
        self.expectedBytes = expectedBytes
        self.sha256 = sha256
        self.gitBlobSHA1 = gitBlobSHA1
        self.onBytesWritten = onBytesWritten
        self.onFinish = onFinish
        self.onError = onError
    }

    func claimCompletion() -> Bool {
        lock.withLock {
            if completed { return false }
            completed = true
            return true
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onBytesWritten(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode) else {
                let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
                throw VerifiedFileDownloader.DownloadError(
                    String(localized: "Model download failed (HTTP \(code)). Please try again.")
                )
            }
            if let expectedBytes, expectedBytes > 0 {
                let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
                guard (attributes[.size] as? NSNumber)?.int64Value == expectedBytes else {
                    throw VerifiedFileDownloader.DownloadError(
                        String(localized: "The model download is incomplete. Please download it again.")
                    )
                }
            }
            if let sha256, !sha256.isEmpty {
                let handle = try FileHandle(forReadingFrom: location)
                defer { try? handle.close() }
                var hash = SHA256()
                while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty { hash.update(data: data) }
                let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
                guard actual == sha256 else {
                    throw VerifiedFileDownloader.DownloadError(
                        String(localized: "The downloaded model failed verification. Please download it again.")
                    )
                }
            } else if let gitBlobSHA1, !gitBlobSHA1.isEmpty {
                let actual = try VerifiedFileDownloader.computeGitBlobSHA1(fileURL: location)
                guard actual == gitBlobSHA1.lowercased() else {
                    throw VerifiedFileDownloader.DownloadError(
                        String(localized: "The downloaded model failed verification. Please download it again.")
                    )
                }
            }
            let keep = FileManager.default.temporaryDirectory
                .appendingPathComponent("frazia-\(UUID().uuidString).tmp")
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
}
