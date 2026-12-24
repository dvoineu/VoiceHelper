import XCTest
@testable import Frazia

final class MultipartAudioTests: XCTestCase {
    func testTenMinuteMultipartThroughput() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VH_HTTP_BENCH"] == "1")
        let samples = [Float](repeating: 0.25, count: ResourceLimits.recordingSamples)
        let body = MultipartAudioBody(samples: samples, model: "fixture", language: "ru", boundary: "fixture")
        var buffer = [UInt8](repeating: 0, count: 32768)
        var received = 0
        let start = ContinuousClock.now
        let producer = body.makeStream()
        defer { producer.cancel(); producer.input.close() }
        producer.input.open()
        while true {
            let n = producer.input.read(&buffer, maxLength: buffer.count)
            XCTAssertGreaterThanOrEqual(n, 0)
            if n <= 0 { break }
            received += n
        }
        let elapsed = start.duration(to: .now)
        XCTAssertEqual(received, body.byteCount)
        print("HTTP_MS multipart=\(SpeechCorpusTests.milliseconds(elapsed)) bytes=\(received)")
    }

    func testStreamMatchesWAVAndMultipartExactlyWithPartialReadsAndReplay() throws {
        let samples: [Float] = [-1, -0.25, 0, 0.5, 1]
        let body = MultipartAudioBody(samples: samples, model: "tiny", language: "ru", boundary: "fixture")
        var expected = Data("--fixture\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        expected.append(AudioEncoding.wav(from: samples))
        expected.append(Data("\r\n--fixture\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\ntiny\r\n--fixture\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nru\r\n--fixture\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\njson\r\n--fixture--\r\n".utf8))
        XCTAssertEqual(body.byteCount, expected.count)
        for readSize in [1, 7, 65536] {
            let producer = body.makeStream()
            defer { producer.cancel() }
            producer.input.open()
            defer { producer.input.close() }
            var received = Data(), bytes = [UInt8](repeating: 0, count: readSize)
            while true {
                let count = producer.input.read(&bytes, maxLength: bytes.count)
                XCTAssertGreaterThanOrEqual(count, 0)
                if count <= 0 { break }
                received.append(contentsOf: bytes.prefix(count))
            }
            XCTAssertEqual(received, expected)
        }
    }

    func testCancelledStalledConsumerStopsProducerWithoutMaterializingAudio() async throws {
        let samples = [Float](repeating: 0.1, count: ResourceLimits.recordingSamples)
        let producer = MultipartAudioBody(samples: samples, model: "test", language: nil, boundary: "fixture").makeStream()
        producer.input.open()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertLessThanOrEqual(producer.generatedBytes, 128 * 1024)
        let start = ContinuousClock.now
        producer.cancel(); producer.input.close()
        while !producer.isFinished, start.duration(to: .now) < .seconds(1) { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(producer.isFinished)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }
}
