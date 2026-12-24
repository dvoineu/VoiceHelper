import Foundation

/// Shared samples and small multipart headers. Audio is never
/// written to disk, including when dictation retention is Off.
struct MultipartAudioBody: Sendable {
    private let samples: [Float]
    private let prefix: Data
    private let suffix: Data
    var byteCount: Int { prefix.count + samples.count * 2 + suffix.count }

    init(samples: [Float], model: String, language: String?, boundary: String) {
        self.samples = samples
        var prefix = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        prefix.append(AudioEncoding.wavHeader(sampleCount: samples.count))
        self.prefix = prefix
        var suffix = "\r\n"
        func field(_ name: String, _ value: String) {
            suffix += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        }
        field("model", model.isEmpty ? "whisper-1" : model)
        if let language, !language.isEmpty, language != "auto" { field("language", language) }
        field("response_format", "json")
        suffix += "--\(boundary)--\r\n"
        self.suffix = Data(suffix.utf8)
    }

    func makeStream() -> MultipartAudioStream { MultipartAudioStream(body: self) }

    /// The caller can split a read anywhere, including between the two bytes of a sample.
    fileprivate func copy(to buffer: UnsafeMutablePointer<UInt8>, from start: Int, count: Int) {
        let end = start + count
        let pcmEnd = prefix.count + samples.count * 2
        if start < prefix.count {
            prefix.copyBytes(to: buffer, from: start..<min(end, prefix.count))
        }
        var position = max(start, prefix.count)
        let limit = min(end, pcmEnd)
        if position < limit {
            samples.withUnsafeBufferPointer { source in
                while position < limit {
                    let byte = position - prefix.count
                    let sample = source[byte / 2]
                    let value = Int16(max(-1, min(1, sample.isFinite ? sample : 0)) * 32767)
                    if byte.isMultiple(of: 2) {
                        buffer[position - start] = UInt8(truncatingIfNeeded: value)
                        position += 1
                    }
                    if position < limit {
                        buffer[position - start] = UInt8(truncatingIfNeeded: value >> 8)
                        position += 1
                    }
                }
            }
        }
        if end > pcmEnd {
            let first = max(start, pcmEnd)
            suffix.copyBytes(to: buffer.advanced(by: first - start), from: (first - pcmEnd)..<(end - pcmEnd))
        }
    }
}

/// URLSession schedules the reader before opening it. Producing bytes on demand
/// avoids signalling an unopened stream or leaving a writer blocked on cancellation.
final class MultipartAudioStream: InputStream, StreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var body: MultipartAudioBody?
    private var offset = 0
    private var status: Stream.Status = .notOpen
    private weak var receiver: StreamDelegate?
    private var schedules: [Schedule] = []

    fileprivate init(body: MultipartAudioBody) {
        self.body = body
        super.init(data: Data())
    }

    var generatedBytes: Int { lock.withLock { offset } }
    override var streamStatus: Stream.Status { lock.withLock { status } }
    override var streamError: Error? { nil }
    override var hasBytesAvailable: Bool { streamStatus == .open }
    override var delegate: StreamDelegate? {
        get { lock.withLock { receiver ?? self } }
        set { lock.withLock { receiver = newValue } }
    }

    override func open() {
        lock.withLock {
            guard status == .notOpen else { return }
            status = .open
            notify(.openCompleted)
            notify(.hasBytesAvailable)
        }
    }

    override func close() {
        lock.withLock {
            status = .closed
            body = nil
            schedules.removeAll()
        }
    }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        lock.withLock {
            if status == .atEnd || len == 0 { return 0 }
            guard status == .open, let body, len > 0 else { return -1 }
            // Bound synchronous work on URLSession's thread, even for a very large request.
            let count = min(len, 32 * 1024, body.byteCount - offset)
            body.copy(to: buffer, from: offset, count: count)
            offset += count
            if offset == body.byteCount {
                status = .atEnd
                self.body = nil
                notify(.endEncountered)
            } else {
                notify(.hasBytesAvailable)
            }
            return count
        }
    }

    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
                            length len: UnsafeMutablePointer<Int>) -> Bool { false }
    override func property(forKey key: Stream.PropertyKey) -> Any? { nil }
    override func setProperty(_ property: Any?, forKey key: Stream.PropertyKey) -> Bool { false }

    // Access to schedule state is serialized by the stream lock. Removing a
    // schedule invalidates outstanding callbacks, including on an early close.
    private final class Schedule {
        let loop: RunLoop
        let mode: RunLoop.Mode
        var pending: Stream.Event = []
        init(_ loop: RunLoop, _ mode: RunLoop.Mode) { self.loop = loop; self.mode = mode }
    }

    override func schedule(in aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {
        lock.withLock {
            guard status != .closed, !schedules.contains(where: { $0.loop === aRunLoop && $0.mode == mode }) else { return }
            schedules.append(Schedule(aRunLoop, mode))
            if status == .open { notify(.hasBytesAvailable) }
        }
    }

    override func remove(from aRunLoop: RunLoop, forMode mode: RunLoop.Mode) {
        lock.withLock { schedules.removeAll { $0.loop === aRunLoop && $0.mode == mode } }
    }

    private func notify(_ event: Stream.Event) {
        for schedule in schedules where !schedule.pending.contains(event) {
            schedule.pending.insert(event)
            schedule.loop.perform(inModes: [schedule.mode]) { [weak self, weak schedule] in
                guard let self else { return }
                let target: StreamDelegate? = self.lock.withLock {
                    guard let schedule, self.status != .closed else { return nil }
                    schedule.pending.remove(event)
                    if event == .hasBytesAvailable && self.status != .open { return nil }
                    return self.receiver
                }
                // A delegate may immediately read more bytes or close the stream.
                target?.stream?(self, handle: event)
            }
        }
    }
}
