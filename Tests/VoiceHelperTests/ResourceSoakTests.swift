import XCTest
import AVFoundation
import Darwin
@testable import VoiceHelper

final class ResourceSoakTests: XCTestCase {
    /// Opt-in paced wall-clock run. Public/generated audio only, never microphone.
    func testPacedResourceSoak() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["VH_RESOURCE_SOAK"] == "1", let path = env["VH_TEST_MODEL_PATH"] else { throw XCTSkip("Opt-in 30-minute resource soak") }
        let seconds = Int(env["VH_SOAK_SECONDS"] ?? "1800") ?? 1800
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let speech = try XCTUnwrap(AudioEncoding.readWAV(root.appendingPathComponent("Vendor/whisper.cpp/samples/jfk.wav")))
        let engine = WhisperEngine()
        let text = try await engine.transcribe(samples: speech.samples, modelPath: path, language: "en")
        XCTAssertTrue(text.lowercased().contains("country"))
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
        buffer.frameLength = 1600; buffer.floatChannelData![0].update(repeating: 0.1, count: 1600)
        let transport = SoakStalledTransport()
        let stream = DeepgramStream(config: .init(apiKey: "fixture", model: "fixture", language: "en"), makeTransport: { _ in transport })
        try stream.connect()
        let capture = try AudioCaptureBuffer(format: format, onLevel: nil, onChunk: { stream.send($0) }, onInterruption: { _ in })
        let start = ContinuousClock.now
        var maxQueue = 0
        var next: UInt64 = 0
        report("loaded", model: path, elapsed: start.duration(to: .now), queue: stream.pendingAudioBytes)
        for tick in 1...(seconds * 10) {
            capture.consume(buffer); maxQueue = max(maxQueue, stream.pendingAudioBytes)
            next += 100_000_000
            let deadline = start.advanced(by: .nanoseconds(Int64(next)))
            if ContinuousClock.now < deadline { try await Task.sleep(until: deadline, clock: .continuous) }
            if tick % 600 == 0 {
                report("paced-\(tick / 10)s", model: path, elapsed: start.duration(to: .now), queue: stream.pendingAudioBytes)
            }
        }
        let recorded = capture.finish()
        XCTAssertEqual(recorded.samples.count, min(seconds * 16000, ResourceLimits.recordingSamples))
        if seconds >= 600 { XCTAssertEqual(recorded.interruption, .recordingLimit) }
        XCTAssertLessThanOrEqual(maxQueue, 512 * 1024)
        // Exercise same-context HTTP generation without full body allocation.
        let producer = MultipartAudioBody(samples: recorded.samples, model: "fixture", language: nil, boundary: "fixture").makeStream()
        producer.input.open()
        var scratch = [UInt8](repeating: 0, count: 32768), uploaded = 0
        while true { let n = producer.input.read(&scratch, maxLength: scratch.count); if n <= 0 { break }; uploaded += n }
        producer.input.close(); producer.cancel()
        XCTAssertGreaterThan(uploaded, recorded.samples.count * 2)
        engine.handleMemoryPressure()
        let recovered = try await engine.transcribe(samples: speech.samples, modelPath: path, language: "en")
        XCTAssertTrue(recovered.lowercased().contains("country"))
        XCTAssertTrue(engine.shutdownAndWait(timeout: 10)); stream.abort()
        report("recovered", model: path, elapsed: start.duration(to: .now), queue: stream.pendingAudioBytes)
    }

    private func report(_ stage: String, model: String, elapsed: Duration, queue: Int) {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        var info = mach_task_basic_info(), count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        print("RESOURCE_SOAK model=\(URL(fileURLWithPath: model).lastPathComponent) stage=\(stage) elapsed=\(elapsed) rss=\(result == KERN_SUCCESS ? info.resident_size : 0) cpu_s=\(cpu) thermal=\(ProcessInfo.processInfo.thermalState.rawValue) queued=\(queue)")
        fflush(stdout)
    }
}

private final class SoakStalledTransport: DeepgramTransport, @unchecked Sendable {
    func resume() {}
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {}
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {}
    func cancel() {}
}
