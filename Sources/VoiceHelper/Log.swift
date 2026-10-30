import Darwin
import Foundation

/// Logs to stderr and appends to ~/Library/Logs/VoiceHelper.log (unbuffered,
/// so a crash or a forced quit never eats recent lines).
func log(_ message: String) { AppLog.shared.write(message) }

/// Every line carries local time and the process id, so a failure can be tied
/// to a session and to the app or a diagnostic run. Test processes log to
/// stderr only and never touch the user's file; `VH_LOG_FILE` redirects it
/// (empty: stderr only). The file rotates once into `VoiceHelper.1.log`.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog(file: defaultFile())
    static let rotationBytes: Int64 = 5 * 1024 * 1024

    let file: URL?
    private let limit: Int64
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    init(file: URL?, limit: Int64 = rotationBytes) {
        self.file = file; self.limit = limit
    }
    deinit { if descriptor >= 0 { close(descriptor) } }

    static func defaultFile(environment: [String: String] = ProcessInfo.processInfo.environment,
                            testing: Bool = NSClassFromString("XCTestCase") != nil) -> URL? {
        if let path = environment["VH_LOG_FILE"] { return path.isEmpty ? nil : URL(fileURLWithPath: path) }
        if testing { return nil }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true).appendingPathComponent("VoiceHelper.log")
    }

    var rotatedFile: URL? {
        file.map { $0.deletingPathExtension().appendingPathExtension("1").appendingPathExtension($0.pathExtension) }
    }

    func line(_ message: String, date: Date = Date()) -> String {
        lock.lock(); defer { lock.unlock() }
        return format(message, date: date)
    }

    func write(_ message: String, date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let data = Data(format(message, date: date).utf8)
        FileHandle.standardError.write(data)
        guard file != nil else { return }
        if descriptor < 0 { descriptor = openFile() }
        guard descriptor >= 0 else { return }
        if lseek(descriptor, 0, SEEK_END) + Int64(data.count) > limit { rotate() }
        guard descriptor >= 0 else { return }
        // O_APPEND keeps whole lines from the app and diagnostic runs intact.
        _ = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    }

    private func format(_ message: String, date: Date) -> String {
        "\(formatter.string(from: date)) [VoiceHelper \(getpid())] \(message)\n"
    }

    private func openFile() -> Int32 {
        guard let file else { return -1 }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
    }

    private func rotate() {
        guard let file, let rotatedFile else { return }
        close(descriptor); descriptor = -1
        // Another process may have rotated already; renaming is atomic, so the
        // worst case is one extra short file, never interleaved lines.
        _ = Darwin.rename(file.path, rotatedFile.path)
        descriptor = openFile()
    }
}
