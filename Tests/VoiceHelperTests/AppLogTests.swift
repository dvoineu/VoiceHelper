import XCTest
@testable import VoiceHelper

final class AppLogTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AppLogTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testLinesCarryLocalTimeAndProcess() throws {
        var parts = DateComponents(); parts.year = 2026; parts.month = 10; parts.day = 30
        parts.hour = 16; parts.minute = 52; parts.second = 56
        let date = try XCTUnwrap(Calendar.current.date(from: parts))
        XCTAssertEqual(AppLog(file: nil).line("audio engine running", date: date),
                       "2026-10-30 16:52:56.000 [VoiceHelper \(getpid())] audio engine running\n")
    }

    func testTestRunsNeverWriteTheUserLog() {
        XCTAssertNil(AppLog.shared.file, "swift test must not append to ~/Library/Logs/VoiceHelper.log")
        XCTAssertNil(AppLog.defaultFile(environment: [:], testing: true))
        XCTAssertEqual(AppLog.defaultFile(environment: [:], testing: false)?.lastPathComponent, "VoiceHelper.log")
        XCTAssertEqual(AppLog.defaultFile(environment: ["VH_LOG_FILE": "/tmp/vh.log"], testing: true)?.path, "/tmp/vh.log")
        XCTAssertNil(AppLog.defaultFile(environment: ["VH_LOG_FILE": ""], testing: false))
    }

    func testAppendsWholeLinesAndRotatesOnceBySize() throws {
        let file = root.appendingPathComponent("Logs/VoiceHelper.log")
        let log = AppLog(file: file, limit: 200)
        XCTAssertEqual(log.rotatedFile?.lastPathComponent, "VoiceHelper.1.log")
        for index in 0..<5 { log.write("line \(index)") }
        let rotated = try String(contentsOf: XCTUnwrap(log.rotatedFile), encoding: .utf8)
        let current = try String(contentsOf: file, encoding: .utf8)
        let lines = (rotated + current).split(separator: "\n")
        XCTAssertEqual(lines.map { $0.split(separator: " ").last.map(String.init) }, (0..<5).map { "\($0)" })
        XCTAssertLessThanOrEqual(try Data(contentsOf: file).count, 200)
        XCTAssertFalse(current.contains("line 0"), "Older lines moved to the rotated file")
        for index in 5..<20 { log.write("line \(index)") }
        let files = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).sorted()
        XCTAssertEqual(files, ["VoiceHelper.1.log", "VoiceHelper.log"], "Only one previous copy is kept")
    }

    func testConcurrentWritersKeepLinesIntact() throws {
        let file = root.appendingPathComponent("VoiceHelper.log")
        let log = AppLog(file: file)
        DispatchQueue.concurrentPerform(iterations: 200) { log.write("worker \($0) done") }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 200)
        XCTAssertTrue(lines.allSatisfy { $0.hasSuffix(" done") && $0.contains("[VoiceHelper \(getpid())] worker ") })
    }
}
