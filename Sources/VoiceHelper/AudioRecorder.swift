import AVFoundation
import Foundation

/// Captures microphone audio, converts it to 16 kHz mono float32 (whisper's
/// native format) and optionally streams 16-bit PCM chunks for live providers.
protocol AudioRecording: AnyObject {
    var onLevel: ((Float) -> Void)? { get set }
    var onChunk: ((Data) -> Void)? { get set }
    func start() throws
    func stop() -> AudioRecorder.Recording
    func cancel()
}

struct PCMChunkBuffer {
    private var samples: [Int16] = []
    mutating func append(_ input: [Float]) -> Data? {
        samples.append(contentsOf: input.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian })
        return samples.count >= 3200 ? flush() : nil
    }
    mutating func flush() -> Data? {
        guard !samples.isEmpty else { return nil }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        samples.removeAll(keepingCapacity: true)
        return data
    }
    mutating func reset() { samples.removeAll(keepingCapacity: true) }
}

final class AudioRecorder: AudioRecording {

    struct Recording: Sendable {
        let samples: [Float]      // 16 kHz, mono, -1...1
        let duration: TimeInterval
    }

    enum RecorderError: LocalizedError {
        case noInput
        case startFailed(String)

        var errorDescription: String? {
            switch self {
            case .noInput: return "No microphone input available."
            case .startFailed(let m): return "Could not start recording: \(m)"
            }
        }
    }

    /// Smoothed RMS level in 0...1, delivered on the audio thread.
    var onLevel: ((Float) -> Void)?
    /// 200 ms chunks of 16-bit little-endian PCM for streaming providers.
    var onChunk: ((Data) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var chunks = PCMChunkBuffer()
    private var acceptingAudio = false
    private var recordingID: UUID?
    private var startedAt: Date?
    private(set) var isRunning = false

    static let sampleRate: Double = 16000

    func start() throws {
        guard !isRunning else { return }
        log("audio: start() called")

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw RecorderError.noInput
        }

        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        ) else { throw RecorderError.noInput }
        let id = UUID()
        lock.lock()
        targetFormat = target
        converter = AVAudioConverter(from: inputFormat, to: target)
        recordingID = id
        samples.removeAll(keepingCapacity: true)
        chunks.reset()
        acceptingAudio = true
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            self?.consume(buffer, recordingID: id)
        }

        engine.prepare()
        log("audio: engine.prepare done")
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            lock.lock(); acceptingAudio = false; recordingID = nil; lock.unlock()
            throw RecorderError.startFailed(error.localizedDescription)
        }
        log("audio: engine.start done")
        startedAt = Date()
        isRunning = true
    }

    func stop() -> Recording {
        guard isRunning else {
            return Recording(samples: [], duration: 0)
        }
        isRunning = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0

        lock.lock()
        acceptingAudio = false
        recordingID = nil
        let collected = samples
        samples.removeAll()
        let tail = chunks.flush()
        // Serialize this callback with consume so finish cannot overtake audio.
        if let tail { onChunk?(tail) }
        lock.unlock()

        return Recording(samples: collected, duration: duration)
    }

    func cancel() {
        guard isRunning else { return }
        isRunning = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock()
        acceptingAudio = false
        recordingID = nil
        samples.removeAll()
        chunks.reset()
        lock.unlock()
    }

    // MARK: - Audio thread

    private func consume(_ buffer: AVAudioPCMBuffer, recordingID id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard acceptingAudio, recordingID == id else { return }
        // Level metering on the raw input.
        if let ch = buffer.floatChannelData {
            let n = Int(buffer.frameLength)
            if n > 0 {
                var sum: Float = 0
                let ptr = ch[0]
                for i in 0..<n {
                    let s = ptr[i]
                    sum += s * s
                }
                let rms = sqrtf(sum / Float(n))
                onLevel?(min(1, rms * 4))
            }
        }

        guard let converter, let targetFormat else { return }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if error != nil { return }

        let n = Int(out.frameLength)
        guard n > 0, let data = out.floatChannelData else { return }
        let ptr = data[0]

        let converted = Array(UnsafeBufferPointer(start: ptr, count: n))
        samples.append(contentsOf: converted)
        if let pending = chunks.append(converted) { onChunk?(pending) }

    }
}

enum AudioEncoding {
    /// 16 kHz mono 16-bit PCM WAV, as consumed by cloud transcription APIs.
    static func wav(from samples: [Float], sampleRate: Double = AudioRecorder.sampleRate) -> Data {
        let pcmCount = samples.count
        var data = Data(capacity: 44 + pcmCount * 2)

        func append(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func append16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }

        let byteRate = UInt32(sampleRate) * 1 * 2
        data.append("RIFF".data(using: .ascii)!)
        append(UInt32(36 + pcmCount * 2))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        append(16)              // fmt chunk size
        append16(1)             // PCM
        append16(1)             // mono
        append(UInt32(sampleRate))
        append(byteRate)
        append16(2)             // block align
        append16(16)            // bits per sample
        data.append("data".data(using: .ascii)!)
        append(UInt32(pcmCount * 2))

        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            append16(UInt16(bitPattern: v))
        }
        return data
    }

    /// Reads a PCM WAV (16-bit, mono or stereo) and converts it to 16 kHz mono
    /// float32 — used by the `--transcribe-test` diagnostics hook.
    static func readWAV(_ url: URL) -> AudioRecorder.Recording? {
        guard let data = try? Data(contentsOf: url), data.count > 44 else { return nil }

        func uint32(_ at: Int) -> UInt32 {
            data.subdata(in: at..<(at + 4)).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        }
        func uint16(_ at: Int) -> UInt16 {
            data.subdata(in: at..<(at + 2)).withUnsafeBytes { $0.load(as: UInt16.self).littleEndian }
        }

        var pos = 12
        var sampleRate: Double = 16000
        var channels = 1
        var bitsPerSample = 16
        var raw: Data?

        while pos + 8 <= data.count {
            let id = String(data: data.subdata(in: pos..<(pos + 4)), encoding: .ascii) ?? ""
            let size = Int(uint32(pos + 4))
            let body = pos + 8
            switch id {
            case "fmt ":
                channels = Int(uint16(body + 2))
                sampleRate = Double(uint32(body + 4))
                bitsPerSample = Int(uint16(body + 14))
            case "data":
                raw = data.subdata(in: body..<min(body + size, data.count))
            default:
                break
            }
            pos = body + size + (size & 1)
        }

        guard let pcm = raw, bitsPerSample == 16, channels >= 1 else { return nil }

        let frameCount = pcm.count / (2 * channels)
        var mono = [Float](repeating: 0, count: frameCount)
        pcm.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
            let int16s = ptr.bindMemory(to: Int16.self)
            for i in 0..<frameCount {
                var sum: Float = 0
                for c in 0..<channels {
                    sum += Float(Int16(littleEndian: int16s[i * channels + c])) / 32768.0
                }
                mono[i] = sum / Float(channels)
            }
        }

        // Resample to 16 kHz with linear interpolation when needed.
        if abs(sampleRate - 16000) > 1 {
            let ratio = sampleRate / 16000
            let outCount = Int(Double(frameCount) / ratio)
            var out = [Float](repeating: 0, count: outCount)
            for i in 0..<outCount {
                let src = Double(i) * ratio
                let idx = Int(src)
                let frac = Float(src - Double(idx))
                let a = mono[idx]
                let b = idx + 1 < mono.count ? mono[idx + 1] : a
                out[i] = a + (b - a) * frac
            }
            mono = out
        }

        let duration = Double(mono.count) / 16000
        return AudioRecorder.Recording(samples: mono, duration: duration)
    }
}
