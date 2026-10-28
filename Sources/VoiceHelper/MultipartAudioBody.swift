import Foundation

/// Immutable shared PCM, small headers, and a bounded stream pair. Audio is never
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

    func makeStream() -> MultipartAudioProducer {
        MultipartAudioProducer(samples: samples, prefix: prefix, suffix: suffix)
    }
}

/// The output stream is opened, scheduled, written and closed on its producer
/// thread only. Cancellation sets a flag; the run loop checks it within 20 ms.
/// This avoids both blocking a shared executor and racing close against write.
final class MultipartAudioProducer: NSObject, StreamDelegate, @unchecked Sendable {
    let input: InputStream
    private let output: OutputStream
    private var samples: [Float]
    private let prefix: Data
    private let suffix: Data
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var generated = 0
    private var stage = 0, sampleIndex = 0, offset = 0
    private var pending = Data()
    var isFinished: Bool { lock.withLock { finished } }
    var generatedBytes: Int { lock.withLock { generated } }

    fileprivate init(samples: [Float], prefix: Data, suffix: Data) {
        var input: InputStream?, output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 64 * 1024, inputStream: &input, outputStream: &output)
        self.input = input!; self.output = output!
        self.samples = samples; self.prefix = prefix; self.suffix = suffix
        super.init()
        Thread.detachNewThread { [self] in
            Thread.current.name = "voicehelper.multipart"
            autoreleasepool {
                self.output.delegate = self
                self.output.schedule(in: .current, forMode: .default)
                self.output.open()
                while !lock.withLock({ cancelled || finished }) {
                    _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
                }
                self.output.close()
                self.output.remove(from: .current, forMode: .default)
                self.output.delegate = nil
                samplesRelease()
                lock.withLock { finished = true }
            }
        }
    }

    func cancel() { lock.withLock { cancelled = true } }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        if eventCode.contains(.errorOccurred) || eventCode.contains(.endEncountered) {
            lock.withLock { finished = true }; return
        }
        guard eventCode.contains(.hasSpaceAvailable) else { return }
        // One bounded chunk per event; never accumulate the rest of the WAV.
        guard !lock.withLock({ cancelled }) else { return }
        if offset == pending.count {
            pending = nextChunk(); offset = 0
            if pending.isEmpty { lock.withLock { finished = true }; return }
            lock.withLock { generated += pending.count }
        }
        let count = pending.withUnsafeBytes { buffer in
            output.write(buffer.bindMemory(to: UInt8.self).baseAddress!.advanced(by: offset), maxLength: pending.count - offset)
        }
        if count > 0 { offset += count }
        else if count < 0 { lock.withLock { finished = true } }
    }

    private func nextChunk() -> Data {
        if stage == 0 { stage = 1; return prefix }
        if sampleIndex < samples.count {
            let end = min(samples.count, sampleIndex + 16384)
            var pcm = Data(capacity: (end - sampleIndex) * 2)
            for sample in samples[sampleIndex..<end] {
                var value = Int16(max(-1, min(1, sample.isFinite ? sample : 0)) * 32767).littleEndian
                withUnsafeBytes(of: &value) { pcm.append(contentsOf: $0) }
            }
            sampleIndex = end
            return pcm
        }
        if stage == 1 { stage = 2; return suffix }
        return Data()
    }

    private func samplesRelease() { samples = []; pending = Data() }
}
