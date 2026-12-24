import XCTest
@testable import Frazia

final class MultipartAudioTests: XCTestCase {
    func testScheduledReaderDoesNotProduceBytesBeforeOpenOrAfterEarlyCancellation() {
        let body = MultipartAudioBody(samples: Array(repeating: 0.25, count: 16000),
                                      model: "fixture", language: "ru", boundary: "fixture")
        for cancel in [false, true] {
            let input = body.makeStream()
            let observer = UploadObserver()
            input.delegate = observer
            input.schedule(in: .current, forMode: .default)
            defer {
                input.remove(from: .current, forMode: .default)
                input.close()
            }
            // URLSession can subscribe before it opens a newly supplied stream.
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.025))
            XCTAssertEqual(input.streamStatus, .notOpen)
            XCTAssertEqual(input.generatedBytes, 0)
            XCTAssertTrue(observer.events.isEmpty)
            if cancel {
                input.close()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.025))
                XCTAssertEqual(input.streamStatus, .closed)
                XCTAssertEqual(input.generatedBytes, 0)
                XCTAssertTrue(observer.events.isEmpty)
            } else {
                input.open()
                let limit = Date(timeIntervalSinceNow: 2)
                while !observer.events.contains(.hasBytesAvailable), Date() < limit {
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
                }
                XCTAssertEqual(observer.events.first, .openCompleted)
                XCTAssertTrue(observer.events.contains(.hasBytesAvailable))
            }
        }
    }

    func testCloseOrUnscheduleInvalidatesQueuedEvents() {
        let body = MultipartAudioBody(samples: [0.25], model: "fixture", language: nil, boundary: "test")
        for close in [false, true] {
            let observer = UploadObserver()
            weak var released: InputStream?
            autoreleasepool {
                let input = body.makeStream()
                released = input
                input.delegate = observer
                input.schedule(in: .current, forMode: .default)
                input.open()
                if close { input.close() }
                else { input.remove(from: .current, forMode: .default) }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
                XCTAssertTrue(observer.events.isEmpty)
                input.close()
            }
            XCTAssertNil(released)
        }
    }

    func testOddByteBoundariesAndNonfiniteSamplesAcrossMultipleChunks() throws {
        let pattern: [Float] = [-2, 0.125, 1, .nan, -.infinity, .infinity, -0.5]
        let samples = (0..<65537).map { pattern[$0 % pattern.count] }
        let expected = AudioEncoding.wav(from: samples.map { $0.isFinite ? $0 : 0 })
        let body = MultipartAudioBody(samples: samples, model: "fixture", language: nil, boundary: "test")
        for size in [8191, 65536] {
            let input = body.makeStream()
            input.open()
            defer { input.close() }
            var received = Data(), buffer = [UInt8](repeating: 0, count: size)
            while input.hasBytesAvailable {
                let count = input.read(&buffer, maxLength: size)
                guard count > 0 else { return XCTFail("No progress while bytes remain") }
                XCTAssertLessThanOrEqual(count, min(size, 32768))
                received.append(contentsOf: buffer.prefix(count))
            }
            XCTAssertEqual(input.streamStatus, .atEnd)
            XCTAssertEqual(input.read(&buffer, maxLength: size), 0)
            XCTAssertEqual(received.count, body.byteCount)
            let start = try XCTUnwrap(received.range(of: Data("RIFF".utf8))?.lowerBound)
            XCTAssertEqual(Data(received.dropFirst(start).prefix(expected.count)), expected)
        }
    }

    func testTenMinuteMultipartThroughput() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["VH_HTTP_BENCH"] == "1")
        let samples = [Float](repeating: 0.25, count: ResourceLimits.recordingSamples)
        let body = MultipartAudioBody(samples: samples, model: "fixture", language: "ru", boundary: "fixture")
        var buffer = [UInt8](repeating: 0, count: 32768)
        var received = 0
        let start = ContinuousClock.now
        let input = body.makeStream()
        defer { input.close() }
        input.open()
        while true {
            let n = input.read(&buffer, maxLength: buffer.count)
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
            let input = body.makeStream()
            input.open()
            defer { input.close() }
            var received = Data(), bytes = [UInt8](repeating: 0, count: readSize)
            while true {
                let count = input.read(&bytes, maxLength: bytes.count)
                XCTAssertGreaterThanOrEqual(count, 0)
                if count <= 0 { break }
                received.append(contentsOf: bytes.prefix(count))
            }
            XCTAssertEqual(received, expected)
        }
    }

    func testCancelledStalledConsumerStopsProducerWithoutMaterializingAudio() async throws {
        let samples = [Float](repeating: 0.1, count: ResourceLimits.recordingSamples)
        let input = MultipartAudioBody(samples: samples, model: "test", language: nil, boundary: "fixture").makeStream()
        input.open()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(input.generatedBytes, 0)
        let start = ContinuousClock.now
        input.close()
        XCTAssertEqual(input.streamStatus, .closed)
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(500))
    }
}

private final class UploadObserver: NSObject, StreamDelegate {
    var events: [Stream.Event] = []
    func stream(_ aStream: Stream, handle eventCode: Stream.Event) { events.append(eventCode) }
}
