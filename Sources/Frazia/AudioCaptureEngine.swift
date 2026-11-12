import AVFoundation
import AudioToolbox
import CoreAudio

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

/// Direct input-only CoreAudio AUHAL capture.
/// Unlike AVAudioEngine, Bus 0 output is disabled before binding CurrentDevice,
/// so macOS never touches output devices, never builds a private Aggregate Device,
/// and never enters AVAudioIOUnit_OSX::_GetHWFormat's unbounded retry loop.
final class NativeAudioCaptureEngine: AudioCaptureEngine {
    private static let hardwareKey = DispatchSpecificKey<Void>()
    private static let hardwareQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "dev.voicehelper.auhal.hardware", qos: .userInitiated)
        queue.setSpecific(key: hardwareKey, value: ())
        return queue
    }()
    fileprivate static let listenerQueue = DispatchQueue(label: "dev.voicehelper.auhal.listener", qos: .userInitiated)

    private let lock = NSLock()
    private var unit: AudioComponentInstance?
    private var boundDeviceID: AudioDeviceID?
    private var format: AVAudioFormat?
    private var initialCapacity: AVAudioFrameCount = 4096
    private var renderContext: AUHALRenderContext?
    private var renderRef: Unmanaged<AUHALRenderContext>?
    private var listenerProxy: AUHALListenerProxy?
    private var listenerRef: Unmanaged<AUHALListenerProxy>?
    private var deviceObservations: [AUHALDeviceObservation] = []
    private var configurationChangedCallback: (() -> Void)?
    private var observedInterruption: AudioInterruption?
    private var unitListenersInstalled = false
    private var isInitialized = false
    private var isStarted = false
    private var hasTap = false
    private var stopped = false

    private static func performHardware<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: hardwareKey) != nil {
            return try work()
        }
        return try hardwareQueue.sync(execute: work)
    }

    func configure(deviceID: UInt32?) throws -> AVAudioFormat {
        try Self.performHardware {
            guard lock.withLock({ !stopped && unit == nil }) else {
                throw AudioRecorder.RecorderError.unavailable
            }
            var selected: AudioDeviceID
            if let explicit = deviceID {
                guard explicit != 0, CoreAudioInputs.isDeviceAlive(explicit),
                      CoreAudioInputs.inputChannelCount(explicit) > 0 else {
                    throw AudioRecorder.RecorderError.unavailable
                }
                selected = explicit
            } else {
                let inventory = try CoreAudioInputs.snapshot()
                selected = inventory.defaultID
                guard selected != 0, inventory.inputs.contains(where: { $0.id == selected }) else {
                    throw AudioRecorder.RecorderError.unavailable
                }
            }

            var description = AudioComponentDescription(
                componentType: kAudioUnitType_Output,
                componentSubType: kAudioUnitSubType_HALOutput,
                componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0,
                componentFlagsMask: 0
            )
            guard let component = AudioComponentFindNext(nil, &description) else {
                throw AudioRecorder.RecorderError.unavailable
            }
            var createdUnit: AudioComponentInstance?
            guard AudioComponentInstanceNew(component, &createdUnit) == noErr, let rawUnit = createdUnit else {
                throw AudioRecorder.RecorderError.unavailable
            }
            var keepUnit = false
            defer {
                if !keepUnit { AudioComponentInstanceDispose(rawUnit) }
            }

            var enableInput: UInt32 = 1
            guard AudioUnitSetProperty(rawUnit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                                       &enableInput, UInt32(MemoryLayout<UInt32>.size)) == noErr else {
                throw AudioRecorder.RecorderError.unavailable
            }
            var disableOutput: UInt32 = 0
            guard AudioUnitSetProperty(rawUnit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0,
                                       &disableOutput, UInt32(MemoryLayout<UInt32>.size)) == noErr else {
                throw AudioRecorder.RecorderError.unavailable
            }

            let idSize = UInt32(MemoryLayout<AudioDeviceID>.size)
            if ProcessInfo.processInfo.environment["VH_AUDIO_TRACE"] == "1" {
                log("audio binding: input-only AUHAL requested=\(selected)")
            }
            guard AudioUnitSetProperty(rawUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &selected, idSize) == noErr else {
                throw AudioRecorder.RecorderError.unavailable
            }
            var actual: AudioDeviceID = 0
            var actualSize = idSize
            guard AudioUnitGetProperty(rawUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &actual, &actualSize) == noErr,
                  actual == selected else {
                throw AudioRecorder.RecorderError.unavailable
            }

            guard let clientFormat = Self.hardwareInputFormat(unit: rawUnit) else {
                throw AudioRecorder.RecorderError.noInput
            }
            var clientASBD = clientFormat.streamDescription.pointee
            guard AudioUnitSetProperty(rawUnit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                       &clientASBD, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr else {
                throw AudioRecorder.RecorderError.unavailable
            }

            var deviceBufferFrames: UInt32 = 2048
            var frameSizeBytes = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioUnitGetProperty(rawUnit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0,
                                     &deviceBufferFrames, &frameSizeBytes)
            var maxSliceFrames: UInt32 = max(4096, deviceBufferFrames)
            _ = AudioUnitSetProperty(rawUnit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                     &maxSliceFrames, UInt32(MemoryLayout<UInt32>.size))
            frameSizeBytes = UInt32(MemoryLayout<UInt32>.size)
            _ = AudioUnitGetProperty(rawUnit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                     &maxSliceFrames, &frameSizeBytes)
            let capacity = AVAudioFrameCount(max(4096, max(deviceBufferFrames, maxSliceFrames)))

            let accepted = lock.withLock { () -> Bool in
                guard !stopped else { return false }
                unit = rawUnit
                boundDeviceID = selected
                format = clientFormat
                initialCapacity = capacity
                return true
            }
            guard accepted else { throw CancellationError() }
            keepUnit = true
            return clientFormat
        }
    }

    func installTap(_ consume: @escaping (AVAudioPCMBuffer) -> Void, configurationChanged: @escaping () -> Void) {
        Self.performHardware {
            let state = lock.withLock { () -> (AudioComponentInstance, AVAudioFormat, AVAudioFrameCount)? in
                guard !stopped, !hasTap, let unit, let format else { return nil }
                return (unit, format, initialCapacity)
            }
            guard let (rawUnit, clientFormat, capacity) = state,
                  let context = AUHALRenderContext(
                      unit: rawUnit,
                      format: clientFormat,
                      initialCapacity: capacity,
                      consume: consume,
                      onRenderError: { [weak self] in self?.handleRenderError() }
                  ) else {
                lock.withLock { observedInterruption = .deviceUnavailable }
                return
            }

            let retainedRender = Unmanaged.passRetained(context)
            var callbackStruct = AURenderCallbackStruct(
                inputProc: Self.renderCallback,
                inputProcRefCon: retainedRender.toOpaque()
            )
            guard AudioUnitSetProperty(rawUnit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                       &callbackStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr else {
                retainedRender.release()
                lock.withLock { observedInterruption = .deviceUnavailable }
                return
            }

            let accepted = lock.withLock { () -> Bool in
                guard !stopped else { return false }
                renderContext = context
                renderRef = retainedRender
                configurationChangedCallback = configurationChanged
                hasTap = true
                return true
            }
            if !accepted {
                context.deactivate()
                var emptyCallback = AURenderCallbackStruct(inputProc: nil, inputProcRefCon: nil)
                _ = AudioUnitSetProperty(rawUnit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                         &emptyCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
                retainedRender.release()
            }
        }
    }

    func start() throws {
        try Self.performHardware {
            let (rawUnit, deviceID, expected) = try lock.withLock { () -> (AudioComponentInstance, AudioDeviceID, AVAudioFormat) in
                if stopped { throw CancellationError() }
                guard hasTap, let unit, let boundDeviceID, let format else {
                    throw AudioRecorder.RecorderError.unavailable
                }
                return (unit, boundDeviceID, format)
            }
            let initStatus = AudioUnitInitialize(rawUnit)
            guard initStatus == noErr else {
                throw AudioRecorder.RecorderError.startFailed("AudioUnitInitialize (\(initStatus))")
            }
            lock.withLock { isInitialized = true }

            let startStatus = AudioOutputUnitStart(rawUnit)
            guard startStatus == noErr else {
                AudioUnitUninitialize(rawUnit)
                lock.withLock { isInitialized = false }
                throw AudioRecorder.RecorderError.startFailed("AudioOutputUnitStart (\(startStatus))")
            }

            guard CoreAudioInputs.isDeviceAlive(deviceID),
                  let current = Self.hardwareInputFormat(unit: rawUnit),
                  !Self.needsRebuild(running: Self.isUnitRunning(rawUnit), expected: expected, current: current) else {
                _ = AudioOutputUnitStop(rawUnit)
                _ = AudioUnitUninitialize(rawUnit)
                lock.withLock { isInitialized = false }
                throw AudioRecorder.RecorderError.unavailable
            }

            // Install unit and device listeners only after AudioOutputUnitStart succeeds,
            // so initialization/start transitions never fire pre-start rebuild events.
            let proxy = AUHALListenerProxy(owner: self)
            let retainedProxy = Unmanaged.passRetained(proxy)
            let proxyPtr = retainedProxy.toOpaque()
            let streamListener = AudioUnitAddPropertyListener(rawUnit, kAudioUnitProperty_StreamFormat, Self.unitPropertyListener, proxyPtr)
            let runListener = AudioUnitAddPropertyListener(rawUnit, kAudioOutputUnitProperty_IsRunning, Self.unitPropertyListener, proxyPtr)
            let installedUnitListeners = streamListener == noErr || runListener == noErr
            if !installedUnitListeners {
                retainedProxy.release()
            }

            let notifyDeviceChange: @Sendable () -> Void = { [weak proxy] in proxy?.notify() }
            var observations: [AUHALDeviceObservation] = []
            for (id, selector, scope) in [
                (deviceID, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
                (deviceID, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
                (deviceID, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput),
                (AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyServiceRestarted, kAudioObjectPropertyScopeGlobal)
            ] {
                if let obs = AUHALDeviceObservation(id: id, selector: selector, scope: scope, changed: notifyDeviceChange) {
                    observations.append(obs)
                }
            }

            let accepted = lock.withLock { () -> Bool in
                guard !stopped else { return false }
                if installedUnitListeners {
                    listenerProxy = proxy
                    listenerRef = retainedProxy
                    unitListenersInstalled = true
                }
                deviceObservations = observations
                isStarted = true
                return true
            }
            guard accepted else {
                proxy.invalidate()
                for observation in observations { observation.remove() }
                if installedUnitListeners {
                    AudioUnitRemovePropertyListenerWithUserData(rawUnit, kAudioUnitProperty_StreamFormat, Self.unitPropertyListener, proxyPtr)
                    AudioUnitRemovePropertyListenerWithUserData(rawUnit, kAudioOutputUnitProperty_IsRunning, Self.unitPropertyListener, proxyPtr)
                    retainedProxy.release()
                }
                _ = AudioOutputUnitStop(rawUnit)
                _ = AudioUnitUninitialize(rawUnit)
                throw CancellationError()
            }
        }
    }

    func interruptionReason() -> AudioInterruption? {
        lock.withLock {
            if let observedInterruption { return observedInterruption }
            guard hasTap, !stopped, isStarted else { return .deviceUnavailable }
            return nil
        }
    }

    static func needsRebuild(running: Bool, expected: AVAudioFormat, current: AVAudioFormat) -> Bool {
        !running || current != expected
    }

    static func makeClientFormat(sampleRate: Double, channels: AVAudioChannelCount) -> AVAudioFormat? {
        guard sampleRate.isFinite, sampleRate > 0, channels > 0, channels <= 64 else { return nil }
        if let standard = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels) {
            return standard
        }
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)) else {
            return nil
        }
        return AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    }

    func stop() {
        let detached = lock.withLock { () -> DetachedResources? in
            guard !stopped else { return nil }
            stopped = true
            hasTap = false
            configurationChangedCallback = nil
            renderContext?.deactivate()
            listenerProxy?.invalidate()
            let resources = DetachedResources(
                unit: unit,
                renderRef: renderRef,
                listenerRef: listenerRef,
                observations: deviceObservations,
                unitListenersInstalled: unitListenersInstalled,
                wasInitialized: isInitialized,
                wasStarted: isStarted
            )
            unit = nil
            boundDeviceID = nil
            format = nil
            renderContext = nil
            renderRef = nil
            listenerProxy = nil
            listenerRef = nil
            deviceObservations = []
            unitListenersInstalled = false
            isInitialized = false
            isStarted = false
            return resources
        }
        guard let detached else { return }
        // Run CoreAudio teardown on the dedicated serial hardware queue so
        // stop()/cancel()/deinit on MainActor never blocks if HAL stalls,
        // while still completing strictly before the next AUHAL configure().
        Self.hardwareQueue.async {
            detached.dispose()
        }
    }

    deinit { stop() }

    fileprivate func handleHardwarePropertyChanged() {
        scheduleHardwareCheck(fallbackReason: nil)
    }

    private func handleRenderError() {
        scheduleHardwareCheck(fallbackReason: .deviceUnavailable)
    }

    private func scheduleHardwareCheck(fallbackReason: AudioInterruption?) {
        Self.hardwareQueue.async { [weak self] in
            self?.evaluateHardwareState(fallbackReason: fallbackReason)
        }
    }

    private func evaluateHardwareState(fallbackReason: AudioInterruption?) {
        let snapshot = lock.withLock { () -> (AudioComponentInstance, AudioDeviceID, AVAudioFormat, (() -> Void)?)? in
            guard !stopped, hasTap, isStarted, let unit, let boundDeviceID, let format else { return nil }
            return (unit, boundDeviceID, format, configurationChangedCallback)
        }
        guard let (rawUnit, deviceID, expected, callback) = snapshot else { return }
        let reason: AudioInterruption?
        if !CoreAudioInputs.isDeviceAlive(deviceID) {
            reason = .deviceUnavailable
        } else if let current = Self.hardwareInputFormat(unit: rawUnit) {
            let running = Self.isUnitRunning(rawUnit)
            if ProcessInfo.processInfo.environment["VH_AUDIO_TRACE"] == "1" {
                log("audio configuration: running=\(running), expected=\(expected.sampleRate)/\(expected.channelCount), current=\(current.sampleRate)/\(current.channelCount)")
            }
            // A healthy started unit with the same format needs no interruption unless render failed.
            reason = Self.needsRebuild(running: running, expected: expected, current: current) ? .configurationChanged : fallbackReason
        } else {
            reason = .deviceUnavailable
        }
        guard let reason else { return }
        lock.withLock {
            if observedInterruption == nil { observedInterruption = reason }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let active = self.lock.withLock { !self.stopped && self.hasTap && self.isStarted }
            if active { callback?() }
        }
    }

    private static func hardwareInputFormat(unit: AudioComponentInstance) -> AVAudioFormat? {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1,
                                   &asbd, &size) == noErr else {
            return nil
        }
        return makeClientFormat(sampleRate: asbd.mSampleRate, channels: asbd.mChannelsPerFrame)
    }

    private static func isUnitRunning(_ unit: AudioComponentInstance) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0,
                                   &running, &size) == noErr else {
            return false
        }
        return running != 0
    }

    private static let renderCallback: AURenderCallback = { inRefCon, ioActionFlags, inTimeStamp, _, inNumberFrames, _ in
        let context = Unmanaged<AUHALRenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
        return context.render(ioActionFlags: ioActionFlags, inTimeStamp: inTimeStamp, inNumberFrames: inNumberFrames)
    }

    private static let unitPropertyListener: AudioUnitPropertyListenerProc = { inRefCon, _, _, _, _ in
        let proxy = Unmanaged<AUHALListenerProxy>.fromOpaque(inRefCon).takeUnretainedValue()
        NativeAudioCaptureEngine.listenerQueue.async { proxy.notify() }
    }

    private struct DetachedResources: @unchecked Sendable {
        let unit: AudioComponentInstance?
        let renderRef: Unmanaged<AUHALRenderContext>?
        let listenerRef: Unmanaged<AUHALListenerProxy>?
        let observations: [AUHALDeviceObservation]
        let unitListenersInstalled: Bool
        let wasInitialized: Bool
        let wasStarted: Bool

        func dispose() {
            for observation in observations { observation.remove() }
            if let unit {
                if unitListenersInstalled, let listenerPtr = listenerRef?.toOpaque() {
                    AudioUnitRemovePropertyListenerWithUserData(unit, kAudioUnitProperty_StreamFormat,
                                                                NativeAudioCaptureEngine.unitPropertyListener, listenerPtr)
                    AudioUnitRemovePropertyListenerWithUserData(unit, kAudioOutputUnitProperty_IsRunning,
                                                                NativeAudioCaptureEngine.unitPropertyListener, listenerPtr)
                }
                if wasStarted { _ = AudioOutputUnitStop(unit) }
                var emptyCallback = AURenderCallbackStruct(inputProc: nil, inputProcRefCon: nil)
                _ = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                         &emptyCallback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
                if wasInitialized { _ = AudioUnitUninitialize(unit) }
                _ = AudioComponentInstanceDispose(unit)
            }
            renderRef?.release()
            listenerRef?.release()
        }
    }
}

private final class AUHALListenerProxy: @unchecked Sendable {
    private let lock = NSLock()
    private weak var owner: NativeAudioCaptureEngine?
    init(owner: NativeAudioCaptureEngine) { self.owner = owner }
    func invalidate() { lock.withLock { owner = nil } }
    func notify() {
        let target = lock.withLock { owner }
        target?.handleHardwarePropertyChanged()
    }
}

private final class AUHALDeviceObservation: @unchecked Sendable {
    private let id: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock
    private let lock = NSLock()
    private var active = true

    init?(id: AudioObjectID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope,
          changed: @escaping @Sendable () -> Void) {
        self.id = id
        self.address = .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        self.block = { _, _ in changed() }
        guard AudioObjectAddPropertyListenerBlock(id, &address, NativeAudioCaptureEngine.listenerQueue, block) == noErr else {
            return nil
        }
    }

    func remove() {
        let shouldRemove = lock.withLock {
            guard active else { return false }
            active = false
            return true
        }
        if shouldRemove {
            AudioObjectRemovePropertyListenerBlock(id, &address, NativeAudioCaptureEngine.listenerQueue, block)
        }
    }

    deinit { remove() }
}

private final class AUHALRenderContext: @unchecked Sendable {
    private let unit: AudioComponentInstance
    private let format: AVAudioFormat
    private let channels: Int
    private let consume: (AVAudioPCMBuffer) -> Void
    private let onRenderError: () -> Void
    private let bufferListRaw: UnsafeMutableRawPointer
    private let bufferListByteCount: Int
    private var pcmBuffer: AVAudioPCMBuffer
    private let stateLock = NSLock()
    private var active = true
    private var reportedError = false

    init?(unit: AudioComponentInstance, format: AVAudioFormat, initialCapacity: AVAudioFrameCount,
          consume: @escaping (AVAudioPCMBuffer) -> Void, onRenderError: @escaping () -> Void) {
        let channels = Int(format.channelCount)
        guard channels > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: initialCapacity) else {
            return nil
        }
        self.unit = unit
        self.format = format
        self.channels = channels
        self.consume = consume
        self.onRenderError = onRenderError
        self.pcmBuffer = pcmBuffer
        let headerOffset = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers) ?? MemoryLayout<UInt32>.size
        let byteCount = max(MemoryLayout<AudioBufferList>.size, headerOffset + channels * MemoryLayout<AudioBuffer>.stride)
        self.bufferListByteCount = byteCount
        self.bufferListRaw = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        self.bufferListRaw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    }

    deinit {
        bufferListRaw.deallocate()
    }

    func deactivate() {
        stateLock.withLock { active = false }
    }

    func render(ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                inTimeStamp: UnsafePointer<AudioTimeStamp>,
                inNumberFrames: UInt32) -> OSStatus {
        guard inNumberFrames > 0 else { return noErr }
        guard stateLock.withLock({ active }) else { return noErr }

        if inNumberFrames > pcmBuffer.frameCapacity {
            guard let grown = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: inNumberFrames) else {
                notifyRenderErrorOnce()
                return kAudioUnitErr_TooManyFramesToProcess
            }
            pcmBuffer = grown
        }
        guard let channelData = pcmBuffer.floatChannelData else {
            notifyRenderErrorOnce()
            return kAudioUnitErr_InvalidParameter
        }

        let ablHeader = bufferListRaw.assumingMemoryBound(to: AudioBufferList.self)
        ablHeader.pointee.mNumberBuffers = UInt32(channels)
        let abl = UnsafeMutableAudioBufferListPointer(ablHeader)
        let byteSize = inNumberFrames * UInt32(MemoryLayout<Float>.size)
        for ch in 0..<channels {
            abl[ch] = AudioBuffer(
                mNumberChannels: 1,
                mDataByteSize: byteSize,
                mData: UnsafeMutableRawPointer(channelData[ch])
            )
        }

        let status = AudioUnitRender(unit, ioActionFlags, inTimeStamp, 1, inNumberFrames, ablHeader)
        guard status == noErr else {
            notifyRenderErrorOnce()
            return status
        }

        for ch in 0..<channels {
            let expectedPtr = UnsafeMutableRawPointer(channelData[ch])
            if let renderedPtr = abl[ch].mData, renderedPtr != expectedPtr {
                channelData[ch].update(from: renderedPtr.assumingMemoryBound(to: Float.self), count: Int(inNumberFrames))
            }
        }
        pcmBuffer.frameLength = inNumberFrames
        consume(pcmBuffer)
        return noErr
    }

    private func notifyRenderErrorOnce() {
        let shouldNotify = stateLock.withLock {
            guard active, !reportedError else { return false }
            reportedError = true
            return true
        }
        if shouldNotify {
            NativeAudioCaptureEngine.listenerQueue.async { [onRenderError] in onRenderError() }
        }
    }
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
