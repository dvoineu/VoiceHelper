import AVFoundation
import Foundation

/// Captures microphone audio, converts it to 16 kHz mono float32 (whisper's
/// native format) and optionally streams 16-bit PCM chunks for live providers.
protocol AudioRecording: AnyObject {
    var onLevel: ((Float) -> Void)? { get set }
    var onChunk: ((Data) -> Void)? { get set }
    var onInterruption: ((AudioInterruption) -> Void)? { get set }
    var inputDeviceID: UInt32? { get set }
    var canAcceptInitialConfiguration: Bool { get }
    func start() throws
    func startAsync() async throws
    func stop() -> AudioRecorder.Recording
    func cancel()
}

extension AudioRecording {
    var onInterruption: ((AudioInterruption) -> Void)? { get { nil } set {} }
    var inputDeviceID: UInt32? { get { nil } set {} }
    var canAcceptInitialConfiguration: Bool { false }
    func startAsync() async throws { try start() }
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

/// Lifecycle methods run on the main thread; tap work belongs to AudioCaptureBuffer.
final class AudioRecorder: AudioRecording {
    private static let startupQueue = DispatchQueue(label: "dev.voicehelper.recorder.startup", qos: .userInitiated)

    private struct StartedCapture: @unchecked Sendable {
        let engine: any AudioCaptureEngine
        let capture: AudioCaptureBuffer
    }

    private struct StartupParameters: @unchecked Sendable {
        let id: UUID
        let deviceID: UInt32?
        let maxSamples: Int
        let timeout: TimeInterval
        let onLevel: ((Float) -> Void)?
        let onChunk: ((Data) -> Void)?
        let makeEngine: () -> any AudioCaptureEngine
    }

    struct Recording: Sendable {
        let samples: [Float]
        let duration: TimeInterval
        var interruption: AudioInterruption? = nil
    }
    enum RecorderError: LocalizedError, Equatable {
        case noInput, unavailable, conversion, timeout, startFailed(String)
        var code: String {
            switch self {
            case .noInput: return "audio-noInput"
            case .unavailable: return "audio-unavailable"
            case .conversion: return AudioInterruption.conversionFailed.code
            case .timeout: return "audio-timeout"
            case .startFailed: return "audio-startFailed"
            }
        }
        var errorDescription: String? {
            switch self {
            case .noInput: return String(localized: "No microphone input is available.")
            case .unavailable: return String(localized: "The selected microphone is unavailable. Choose an available microphone in Settings → Recognition.")
            case .conversion: return AudioInterruption.conversionFailed.message
            case .timeout: return String(localized: "The microphone did not respond in time. Check the microphone or choose another in Settings → Microphone.")
            case .startFailed(let message): return String(localized: "Could not start recording: \(message)")
            }
        }
    }
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    var onInterruption: ((AudioInterruption) -> Void)?
    var inputDeviceID: UInt32?
    private let makeEngine: () -> any AudioCaptureEngine
    private let maxSamples: Int
    private let startupTimeout: TimeInterval
    private let startupLock = NSLock()
    private var pendingStartup: AudioHardwareDeadline.Handle?
    private var engine: (any AudioCaptureEngine)?
    private var capture: AudioCaptureBuffer?
    private var recordingID: UUID?
    private var watchdog: Timer?
    private(set) var isRunning = false
    static let sampleRate: Double = 16000
    var canAcceptInitialConfiguration: Bool {
        isRunning && capture?.hasReceivedInput == false && engine?.interruptionReason() == nil
    }

    init(maxSamples: Int = ResourceLimits.recordingSamples,
         startupTimeout: TimeInterval = 3,
         makeEngine: @escaping () -> any AudioCaptureEngine = { NativeAudioCaptureEngine() }) {
        self.maxSamples = maxSamples
        self.startupTimeout = startupTimeout
        self.makeEngine = makeEngine
    }
    deinit {
        abortPendingStartup()
        watchdog?.invalidate()
        capture?.discard()
        engine?.stop()
    }

    private func abortPendingStartup() {
        let handle = startupLock.withLock { () -> AudioHardwareDeadline.Handle? in
            let current = pendingStartup
            pendingStartup = nil
            return current
        }
        handle?.abort(with: CancellationError())
    }

    func start() throws {
        guard !isRunning else { return }
        abortPendingStartup()
        let backend = makeEngine(), id = UUID()
        do {
            let format = try backend.configure(deviceID: inputDeviceID)
            let capture = try AudioCaptureBuffer(format: format, maxSamples: maxSamples, onLevel: onLevel, onChunk: onChunk,
                onInterruption: { [weak self] reason in self?.enqueueInterruption(reason, id: id) })
            self.capture = capture; engine = backend; recordingID = id
            backend.installTap({ capture.consume($0) }, configurationChanged: { [weak backend] in
                capture.interrupt(backend?.interruptionReason() ?? .configurationChanged)
            })
            try backend.start()
            isRunning = true
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak capture] _ in capture?.checkForStall() }
            watchdog = timer; RunLoop.main.add(timer, forMode: .common)
            log("audio: engine started")
        } catch {
            capture?.discard(); capture = nil; recordingID = nil; engine = nil
            backend.stop(); isRunning = false
            throw error
        }
    }

    func startAsync() async throws {
        let params: StartupParameters? = await MainActor.run {
            guard !isRunning else { return nil }
            abortPendingStartup()
            let id = UUID()
            recordingID = id
            return StartupParameters(
                id: id,
                deviceID: inputDeviceID,
                maxSamples: maxSamples,
                timeout: startupTimeout,
                onLevel: onLevel,
                onChunk: onChunk,
                makeEngine: makeEngine
            )
        }
        guard let params else { return }

        do {
            let started = try await AudioHardwareDeadline.run(
                timeout: params.timeout,
                on: Self.startupQueue,
                onHandle: { [startupLock] handle in
                    startupLock.withLock { self.pendingStartup = handle }
                },
                onAbandoned: { (abandoned: StartedCapture) in
                    abandoned.capture.discard()
                    abandoned.engine.stop()
                },
                operation: { [weak self] handle in
                    let backend = params.makeEngine()
                    let format: AVAudioFormat
                    do {
                        format = try backend.configure(deviceID: params.deviceID)
                    } catch {
                        backend.stop()
                        throw error
                    }
                    if handle.isAborted {
                        backend.stop()
                        throw CancellationError()
                    }
                    let capture: AudioCaptureBuffer
                    do {
                        capture = try AudioCaptureBuffer(
                            format: format,
                            maxSamples: params.maxSamples,
                            onLevel: params.onLevel,
                            onChunk: params.onChunk,
                            onInterruption: { [weak self] reason in self?.enqueueInterruption(reason, id: params.id) }
                        )
                    } catch {
                        backend.stop()
                        throw error
                    }
                    if handle.isAborted {
                        capture.discard()
                        backend.stop()
                        throw CancellationError()
                    }
                    backend.installTap({ capture.consume($0) }, configurationChanged: { [weak backend] in
                        capture.interrupt(backend?.interruptionReason() ?? .configurationChanged)
                    })
                    do {
                        try backend.start()
                    } catch {
                        capture.discard()
                        backend.stop()
                        throw error
                    }
                    return StartedCapture(engine: backend, capture: capture)
                }
            )
            try await MainActor.run {
                startupLock.withLock { pendingStartup = nil }
                guard recordingID == params.id, !Task.isCancelled else {
                    started.capture.discard()
                    started.engine.stop()
                    throw CancellationError()
                }
                self.capture = started.capture
                self.engine = started.engine
                self.isRunning = true
                let capturedBuffer = started.capture
                let timer = Timer(timeInterval: 0.5, repeats: true) { [weak capturedBuffer] _ in
                    capturedBuffer?.checkForStall()
                }
                self.watchdog = timer
                RunLoop.main.add(timer, forMode: .common)
                log("audio: engine started")
            }
        } catch {
            await MainActor.run {
                startupLock.withLock { pendingStartup = nil }
                if recordingID == params.id, !isRunning {
                    recordingID = nil
                }
            }
            throw error
        }
    }

    func stop() -> Recording {
        abortPendingStartup()
        guard let capture else { recordingID = nil; isRunning = false; return .init(samples: [], duration: 0) }
        watchdog?.invalidate(); watchdog = nil
        if let reason = engine?.interruptionReason() { capture.interrupt(reason) }
        recordingID = nil; isRunning = false
        let recording = capture.finish()
        engine?.stop(); engine = nil; self.capture = nil
        return recording
    }
    func cancel() {
        abortPendingStartup()
        watchdog?.invalidate(); watchdog = nil
        recordingID = nil; isRunning = false
        capture?.discard(); capture = nil
        engine?.stop(); engine = nil
    }
    private func enqueueInterruption(_ reason: AudioInterruption, id: UUID) {
        // Never tear down an engine on its internal notification/audio queue.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recordingID == id, self.isRunning else { return }
            self.onInterruption?(reason)
        }
    }
}

enum AudioEncoding {
    /// 16 kHz mono 16-bit PCM WAV, as consumed by cloud transcription APIs.
    static func wav(from samples: [Float], sampleRate: Double = AudioRecorder.sampleRate) -> Data {
        var data = wavHeader(sampleCount: samples.count, sampleRate: sampleRate)
        data.reserveCapacity(44 + samples.count * 2)
        for s in samples {
            var value = Int16(max(-1, min(1, s)) * 32767).littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func wavHeader(sampleCount pcmCount: Int, sampleRate: Double = AudioRecorder.sampleRate) -> Data {
        var data = Data(capacity: 44)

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

    /// Writes 16 kHz mono 16-bit PCM WAV atomically to `url`.
    static func writeWAV(samples: [Float], to url: URL, sampleRate: Double = AudioRecorder.sampleRate) throws {
        let data = wav(from: samples, sampleRate: sampleRate)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Reads any AVFoundation-supported audio file (.wav, .m4a, .mp3, .aac, .caf, .aiff, .flac)
    /// and converts it to 16 kHz mono float32 PCM samples.
    static func readAudioFile(_ url: URL) async -> AudioRecorder.Recording? {
        if url.pathExtension.lowercased() == "wav", let direct = readWAV(url) {
            return direct
        }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            return readWAV(url)
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioRecorder.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
        ]
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var samples: [Float] = []
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(blockBuffer)
            guard byteCount > 0 else { continue }
            var chunk = [Float](repeating: 0, count: byteCount / MemoryLayout<Float>.size)
            CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: byteCount, destination: &chunk)
            samples.append(contentsOf: chunk)
        }
        guard reader.status == .completed, !samples.isEmpty else { return nil }
        let duration = Double(samples.count) / AudioRecorder.sampleRate
        return AudioRecorder.Recording(samples: samples, duration: duration)
    }
}
