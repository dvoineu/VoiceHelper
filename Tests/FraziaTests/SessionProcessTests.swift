import XCTest
import Darwin
@testable import Frazia

/// Real process boundaries: fixture-only data/key; never touches user history.
final class SessionProcessTests: XCTestCase {
    func testSIGKILLRecoversOnlyConfirmedRecordingPrefixInFreshProcess() async throws {
        guard ProcessInfo.processInfo.environment["VH_SESSION_WORKER"] == nil else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh-process-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let child = try worker("record", root)
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        let marker = root.appendingPathComponent("confirmed")
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: marker.path), child.isRunning, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard FileManager.default.fileExists(atPath: marker.path) else {
            let status = child.isRunning ? -1 : Int(child.terminationStatus)
            throw NSError(domain: "Child never committed recording", code: status)
        }
        kill(child.processIdentifier, SIGKILL); child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        let recovery = try worker("recover", root); recovery.waitUntilExit()
        XCTAssertEqual(recovery.terminationStatus, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("recovered").path))
        print("RECOVERY_METRIC SIGKILL -> fresh process: confirmed 2-second prefix, interrupted, zero API calls")
    }

    @MainActor
    func testWorker() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let mode = env["VH_SESSION_WORKER"], let path = env["VH_SESSION_ROOT"] else { return }
        let root = URL(fileURLWithPath: path)
        let store = SessionStore(directory: root.appendingPathComponent("sessions"), retention: .oneDay, keyProvider: FixtureSessionKey())
        if mode.hasPrefix("long-") {
            let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let fixture = try XCTUnwrap(AudioEncoding.readWAV(sourceRoot.appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav")))
            var samples = [Float](); while samples.count < 960000 { samples.append(contentsOf: fixture.samples) }
            let audio = AudioRecorder.Recording(samples: Array(samples.prefix(960000)), duration: 60)
            var calls = 0, insertions = 0
            let state = AppState(recorder: PublicFixtureRecorder(audio), requestMicrophone: { true }, systemIntegration: false,
                recognize: { recording, config in
                    calls += 1
                    return try await OpenAITranscriber.transcribe(recording, config: config.openAI)
                }, insertText: { _, _, _, _, _ in insertions += 1; return .attemptedUnverified }, sessionStore: store)
            state.openAIKey = "fixture-current-key"
            await state.dictations.refresh(); XCTAssertEqual(calls, 0)
            if mode == "long-offline" {
                state.provider = .openai; state.openAIBaseURL = "http://127.0.0.1:14683/v1"; state.openAIModel = "fixture-model"; state.languageCode = "en"
                state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
                await state.dictations.refresh()
                let row = try XCTUnwrap(state.dictations.records.first)
                XCTAssertEqual(row.status, .failed); XCTAssertEqual(row.audioBytes, 1920000); XCTAssertEqual(calls, 1)
                try Data(row.id.uuidString.utf8).write(to: root.appendingPathComponent("long-uuid"))
                print("RECOVERY_LONG offline: 60s, one attempt, saved UUID \(row.id)")
            } else {
                let row = try XCTUnwrap(state.dictations.records.first)
                XCTAssertEqual(row.id.uuidString, try String(contentsOf: root.appendingPathComponent("long-uuid")))
                state.retryDictation(row); await state.waitForCompletion(); await state.dictations.refresh()
                let ready = try XCTUnwrap(state.dictations.records.first)
                XCTAssertEqual(ready.text, "Public fixture recovered after offline restart.")
                XCTAssertEqual(ready.attempts, 2); XCTAssertEqual(calls, 1); XCTAssertEqual(insertions, 0)
                print("RECOVERY_LONG retry: same UUID, one explicit request, current key, zero insertions")
            }
            state.shutdown(); await store.flush()
        } else if mode == "record" {
            let row = try await store.begin(config: .init(provider: .local, model: "tiny", language: "en"))
            store.appendPCM(Data(repeating: 1, count: 64000), to: row.id)
            await store.flush()
            try Data(row.id.uuidString.utf8).write(to: root.appendingPathComponent("confirmed"), options: .atomic)
            try await Task.sleep(nanoseconds: 30_000_000_000)
        } else {
            let state = AppState(systemIntegration: false, recognize: { _, _ in XCTFail("Automatic request on restart"); return "" }, sessionStore: store)
            await state.dictations.refresh()
            let row = try XCTUnwrap(state.dictations.records.first)
            XCTAssertEqual(row.status, .interrupted); XCTAssertTrue(row.isPartial)
            XCTAssertEqual(row.audioBytes, 64000)
            let audio = try await store.audio(row.id); XCTAssertEqual(audio.samples.count, 32000)
            try Data("ok".utf8).write(to: root.appendingPathComponent("recovered"))
            state.shutdown(); await store.flush()
        }
    }

    private func worker(_ mode: String, _ root: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xctest", "-XCTest", "FraziaTests.SessionProcessTests/testWorker", Bundle(for: SessionProcessTests.self).bundleURL.path]
        var env = ProcessInfo.processInfo.environment
        for key in Array(env.keys) where key.hasPrefix("XCTest") || key.hasPrefix("IDE") || key == "DYLD_INSERT_LIBRARIES" {
            env.removeValue(forKey: key)
        }
        env["VH_SESSION_WORKER"] = mode; env["VH_SESSION_ROOT"] = root.path
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run(); return process
    }
}

private final class PublicFixtureRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    let audio: AudioRecorder.Recording
    init(_ audio: AudioRecorder.Recording) { self.audio = audio }
    func start() throws {
        let pcm = SessionStore.pcm(audio.samples)
        for offset in stride(from: 0, to: pcm.count, by: 32000) {
            onChunk?(pcm.subdata(in: offset..<min(offset + 32000, pcm.count)))
        }
    }
    func stop() -> AudioRecorder.Recording { audio }
    func cancel() {}
}
