import Foundation

/// Logs to stderr and appends to ~/Library/Logs/VoiceHelper.log (unbuffered,
/// so a crash or a forced quit never eats recent lines).
func log(_ message: String) {
    let line = "[VoiceHelper] \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))

    let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Logs", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("VoiceHelper.log")

    if !FileManager.default.fileExists(atPath: file.path) {
        FileManager.default.createFile(atPath: file.path, contents: nil)
    }
    if let handle = try? FileHandle(forWritingTo: file) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }
}
