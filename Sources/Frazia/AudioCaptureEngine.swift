import AVFoundation
import AudioToolbox

/// Hardware boundary. A backend is used for exactly one recording.
protocol AudioCaptureEngine: AnyObject {
    func configure(deviceID: UInt32?) throws -> AVAudioFormat
    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void)
    func start() throws
    func interruptionReason() -> AudioInterruption?
    func stop()
}

extension AudioCaptureEngine {
    func interruptionReason() -> AudioInterruption? { nil }
}

final class NativeAudioCaptureEngine: AudioCaptureEngine {
    private let engine = AVAudioEngine()
    private var input: AVAudioInputNode?
    private var format: AVAudioFormat?
    private var observer: NSObjectProtocol?
    private var hasTap = false

    func configure(deviceID: UInt32?) throws -> AVAudioFormat {
        let inventory = try CoreAudioInputs.snapshot()
        var selected = deviceID ?? inventory.defaultID
        guard selected != 0, inventory.inputs.contains(where: { $0.id == selected }) else { throw AudioRecorder.RecorderError.unavailable }
        let node = engine.inputNode
        guard let unit = node.audioUnit else { throw AudioRecorder.RecorderError.unavailable }
        var actual: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &actual, &size) == noErr else {
            throw AudioRecorder.RecorderError.unavailable
        }
        if ProcessInfo.processInfo.environment["VH_AUDIO_TRACE"] == "1" { log("audio binding: current=\(actual), requested=\(selected)") }
        if actual != selected {
            guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &selected, size) == noErr else {
                throw AudioRecorder.RecorderError.unavailable
            }
        }
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &actual, &size) == noErr,
              actual == selected else { throw AudioRecorder.RecorderError.unavailable }
        let hardware = node.inputFormat(forBus: 0), output = node.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0, output.sampleRate > 0, output.channelCount > 0 else {
            throw AudioRecorder.RecorderError.noInput
        }
        input = node; format = output
        return output
    }

    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void) {
        guard let input, let format else { return }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.hasTap, let node = self.input, let expected = self.format else { return }
                let current = node.outputFormat(forBus: 0)
                if ProcessInfo.processInfo.environment["VH_AUDIO_TRACE"] == "1" {
                    log("audio configuration: running=\(self.engine.isRunning), expected=\(expected.sampleRate)/\(expected.channelCount), current=\(current.sampleRate)/\(current.channelCount)")
                }
                // Binding our input unit may queue an earlier setup notification.
                // A healthy engine with the same format needs no interruption.
                if self.interruptionReason() != nil { configurationChanged() }
            }
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in consume(buffer) }
        hasTap = true
    }
    func start() throws { engine.prepare(); try engine.start() }
    func interruptionReason() -> AudioInterruption? {
        guard hasTap, let input, let format else { return .deviceUnavailable }
        return Self.needsRebuild(running: engine.isRunning, expected: format, current: input.outputFormat(forBus: 0)) ? .configurationChanged : nil
    }
    static func needsRebuild(running: Bool, expected: AVAudioFormat, current: AVAudioFormat) -> Bool {
        !running || current != expected
    }
    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        if hasTap { input?.removeTap(onBus: 0); hasTap = false }
        engine.stop(); input = nil; format = nil
    }
    deinit { stop() }
}

/// One recording's converter and buffers; lock serializes tap, stop and revoke.
final class AudioCaptureBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let format: AVAudioFormat
    private let target: AVAudioFormat
    private let convert: (AVAudioPCMBuffer, AVAudioPCMBuffer) throws -> Void
    private let drain: ((AVAudioPCMBuffer) throws -> Void)?
    private let onLevel: ((Float) -> Void)?
    private let onChunk: ((Data) -> Void)?
    private let onInterruption: (AudioInterruption) -> Void
    private var samples: [Float] = []
    private var chunks = PCMChunkBuffer()
    private var accepting = true
    private var finished = false
    private var sourceFrames = 0
    private var interruption: AudioInterruption?
    private var lastInputAt = ProcessInfo.processInfo.systemUptime
    private let maxSamples: Int
    var hasReceivedInput: Bool { lock.withLock { sourceFrames > 0 } }

    init(format: AVAudioFormat, maxSamples: Int = ResourceLimits.recordingSamples,
         convert: ((AVAudioPCMBuffer, AVAudioPCMBuffer) throws -> Void)? = nil,
         onLevel: ((Float) -> Void)?, onChunk: ((Data) -> Void)?, onInterruption: @escaping (AudioInterruption) -> Void) throws {
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(standardFormatWithSampleRate: AudioRecorder.sampleRate, channels: 1),
              let converter = AVAudioConverter(from: format, to: target) else { throw AudioRecorder.RecorderError.conversion }
        converter.downmix = true
        precondition(maxSamples > 0)
        self.maxSamples = maxSamples
        // Avoid geometric Array growth and a transient second full PCM buffer.
        samples.reserveCapacity(maxSamples)
        self.format = format; self.target = target
        self.onLevel = onLevel; self.onChunk = onChunk; self.onInterruption = onInterruption
        self.convert = convert ?? { input, output in
            var consumed = false, error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if consumed { state.pointee = .noDataNow; return nil }
                consumed = true; state.pointee = .haveData; return input
            }
            if status == .error || error != nil { throw AudioRecorder.RecorderError.conversion }
        }
        drain = convert == nil ? { output in
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                state.pointee = .endOfStream; return nil
            }
            if status == .error || error != nil { throw AudioRecorder.RecorderError.conversion }
        } : nil
    }

    func consume(_ input: AVAudioPCMBuffer) {
        let failure: AudioInterruption? = lock.withLock {
            guard accepting, !finished else { return nil }
            func fail(_ reason: AudioInterruption) -> AudioInterruption {
                accepting = false; interruption = reason; return reason
            }
            guard input.format == format else {
                if ProcessInfo.processInfo.environment["VH_AUDIO_TRACE"] == "1" { log("audio tap format: expected=\(format), current=\(input.format)") }
                return fail(.configurationChanged)
            }
            guard input.frameLength > 0 else { return nil }
            let capacity = ceil(Double(input.frameLength) * target.sampleRate / format.sampleRate) + 64
            guard capacity.isFinite, capacity > 0, capacity <= Double(ResourceLimits.convertedBlockFrames),
                  let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(capacity)) else {
                return fail(.conversionFailed)
            }
            do { try convert(input, output) } catch { return fail(.conversionFailed) }
            sourceFrames += Int(input.frameLength)
            lastInputAt = ProcessInfo.processInfo.systemUptime
            guard output.frameLength > 0 else { return nil }
            guard let data = output.floatChannelData else { return fail(.conversionFailed) }
            let count = min(Int(output.frameLength), maxSamples - samples.count)
            let converted = Array(UnsafeBufferPointer(start: data[0], count: count))
            guard converted.allSatisfy(\.isFinite) else { return fail(.conversionFailed) }
            let rms = sqrt(converted.reduce(Float(0)) { $0 + $1 * $1 } / Float(converted.count))
            onLevel?(min(1, rms * 4))
            samples.append(contentsOf: converted)
            if let pending = chunks.append(converted) { onChunk?(pending) }
            if samples.count == maxSamples { return fail(.recordingLimit) }
            return nil
        }
        if let failure {
            onInterruption(failure)
        }
    }

    func interrupt(_ reason: AudioInterruption) {
        let report = lock.withLock {
            guard !finished, interruption == nil else { return false }
            accepting = false; interruption = reason; return true
        }
        if report { onInterruption(reason) }
    }

    func checkForStall() {
        let report = lock.withLock {
            guard !finished, accepting, ProcessInfo.processInfo.systemUptime - lastInputAt >= 3 else { return false }
            accepting = false; interruption = .inputStalled; return true
        }
        if report { onInterruption(.inputStalled) }
    }

    func finish() -> AudioRecorder.Recording {
        lock.withLock {
            guard !finished else { return .init(samples: [], duration: 0) }
            accepting = false; finished = true
            // End-of-stream releases the sample rate converter's buffered tail.
            // Bound both the drain loop and output to the actual source duration.
            if interruption != .conversionFailed, let drain {
                let sourceCount = Int((Double(sourceFrames) * target.sampleRate / format.sampleRate).rounded(.down))
                let expected = min(maxSamples, sourceCount)
                for _ in 0..<16 where samples.count < expected {
                    guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) else { interruption = .conversionFailed; break }
                    do { try drain(output) } catch { interruption = .conversionFailed; break }
                    guard output.frameLength > 0, let data = output.floatChannelData else { break }
                    let tail = Array(UnsafeBufferPointer(start: data[0], count: min(Int(output.frameLength), expected - samples.count)))
                    guard tail.allSatisfy(\.isFinite) else { interruption = .conversionFailed; break }
                    samples.append(contentsOf: tail)
                    if let pending = chunks.append(tail) { onChunk?(pending) }
                }
                if samples.count < expected { interruption = .conversionFailed }
                else if sourceCount >= maxSamples, interruption == nil { interruption = .recordingLimit }
            }
            let collected = samples; samples.removeAll()
            if let tail = chunks.flush() { onChunk?(tail) }
            return .init(samples: collected, duration: Double(collected.count) / AudioRecorder.sampleRate, interruption: interruption)
        }
    }
    func discard() { lock.withLock { accepting = false; finished = true; samples.removeAll(); chunks.reset() } }
}
