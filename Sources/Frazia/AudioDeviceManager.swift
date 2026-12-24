import AppKit
import Combine
import CoreAudio

enum AudioInterruption: String, Sendable {
    case deviceUnavailable, inputChanged, configurationChanged, conversionFailed, inputStalled, systemSleep, recordingLimit
    var code: String { "audio-" + rawValue }
    var message: String {
        switch self {
        case .deviceUnavailable: return String(localized: "The microphone is unavailable. Choose an available microphone in Settings → Recognition.")
        case .inputChanged: return String(localized: "The microphone changed. Start a new dictation when you are ready.")
        case .configurationChanged: return String(localized: "The audio format changed. Start a new dictation when you are ready.")
        case .conversionFailed: return String(localized: "Audio conversion stopped. Check the microphone and try again.")
        case .inputStalled: return String(localized: "The microphone stopped providing audio. Check the input and start a new dictation.")
        case .systemSleep: return String(localized: "Dictation stopped when this Mac went to sleep.")
        case .recordingLimit: return String(localized: "Dictation stopped at the 10-minute recording limit. Start a new dictation to continue.")
        }
    }
}

struct AudioInputDevice: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let sampleRate: Double
    let channels: UInt32
    /// `kAudioDevicePropertyTransportType`; nil when it was not read (fixtures).
    var transport: UInt32? = nil

    /// Loopback and meeting devices (BlackHole, Teams, Zoom, aggregates) that
    /// often deliver silence when they become the system default input.
    var isVirtual: Bool { transport.map(AudioTransport.isVirtual) ?? false }
    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var displayName: String { isVirtual ? String(localized: "\(name) (virtual)") : name }
}

enum AudioTransport {
    static func isVirtual(_ transport: UInt32) -> Bool {
        [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
         kAudioDeviceTransportTypeAutoAggregate, kAudioDeviceTransportTypeUnknown].contains(transport)
    }
}

struct AudioInputSnapshot: Equatable, Sendable {
    var inputs: [AudioInputDevice] = []
    var defaultID: AudioDeviceID = 0

    /// Physical microphones first, virtual and aggregate devices at the end.
    var orderedForPicker: [AudioInputDevice] {
        inputs.filter { !$0.isVirtual } + inputs.filter(\.isVirtual)
    }

    /// Auto: the system default when it is a real microphone; otherwise the
    /// last physical microphone used, the built-in one, or any physical one.
    func automaticInput(lastPhysicalUID: String?) -> (input: AudioInputDevice?, substituted: Bool) {
        let systemDefault = inputs.first { $0.id == defaultID }
        if let systemDefault, !systemDefault.isVirtual { return (systemDefault, false) }
        if let lastPhysicalUID, let last = inputs.first(where: { $0.uid == lastPhysicalUID && !$0.isVirtual }) { return (last, true) }
        if let builtIn = inputs.first(where: { $0.isBuiltIn }) { return (builtIn, true) }
        if let physical = inputs.first(where: { !$0.isVirtual }) { return (physical, true) }
        return (systemDefault, false)
    }
}

/// Runs blocking CoreAudio HAL work off MainActor with a hard deadline and
/// task-cancellation escape hatch. If the caller times out or cancels while a
/// native HAL call is wedged, the caller resumes immediately and `onAbandoned`
/// cleans up any late result on the worker queue if the HAL eventually returns.
enum AudioHardwareDeadline {
    private final class Attempt<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private let onAbandoned: (@Sendable (Value) -> Void)?
        private var continuation: CheckedContinuation<Value, Error>?
        private var settledResult: Result<Value, Error>?
        private var timer: DispatchWorkItem?
        private var finished = false
        private var aborted = false

        init(onAbandoned: (@Sendable (Value) -> Void)?) {
            self.onAbandoned = onAbandoned
        }

        var isAborted: Bool { lock.withLock { aborted } }

        func install(_ continuation: CheckedContinuation<Value, Error>, timeout: TimeInterval, timeoutError: Error) {
            let immediate: Result<Value, Error>? = lock.withLock {
                if let settledResult { return settledResult }
                self.continuation = continuation
                let item = DispatchWorkItem { [weak self] in
                    self?.abort(with: timeoutError)
                }
                self.timer = item
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0.001, timeout), execute: item)
                return nil
            }
            if let immediate { continuation.resume(with: immediate) }
        }

        func complete(_ result: Result<Value, Error>) {
            var waiter: CheckedContinuation<Value, Error>?
            var abandonedValue: Value?
            lock.withLock {
                if finished {
                    if case .success(let value) = result { abandonedValue = value }
                    return
                }
                finished = true
                timer?.cancel()
                timer = nil
                if let pending = continuation {
                    continuation = nil
                    waiter = pending
                } else {
                    settledResult = result
                }
            }
            if let abandonedValue { onAbandoned?(abandonedValue) }
            waiter?.resume(with: result)
        }

        func abort(with error: Error) {
            let waiter: CheckedContinuation<Value, Error>? = lock.withLock {
                aborted = true
                guard !finished else { return nil }
                finished = true
                timer?.cancel()
                timer = nil
                let result: Result<Value, Error> = .failure(error)
                if let pending = continuation {
                    continuation = nil
                    return pending
                }
                settledResult = result
                return nil
            }
            waiter?.resume(throwing: error)
        }
    }

    final class Handle: @unchecked Sendable {
        fileprivate let abortClosure: @Sendable (Error) -> Void
        fileprivate let checkAborted: @Sendable () -> Bool
        fileprivate init(abort: @escaping @Sendable (Error) -> Void, isAborted: @escaping @Sendable () -> Bool) {
            self.abortClosure = abort
            self.checkAborted = isAborted
        }
        var isAborted: Bool { checkAborted() }
        func abort(with error: Error = CancellationError()) { abortClosure(error) }
    }

    static func run<Value: Sendable>(
        timeout: TimeInterval,
        timeoutError: Error = AudioRecorder.RecorderError.timeout,
        on queue: DispatchQueue,
        onHandle: ((Handle) -> Void)? = nil,
        onAbandoned: (@Sendable (Value) -> Void)? = nil,
        operation: @escaping @Sendable (Handle) throws -> Value
    ) async throws -> Value {
        let attempt = Attempt<Value>(onAbandoned: onAbandoned)
        let handle = Handle(abort: { attempt.abort(with: $0) }, isAborted: { attempt.isAborted })
        onHandle?(handle)
        if Task.isCancelled {
            attempt.abort(with: CancellationError())
            throw CancellationError()
        }
        queue.async {
            guard !handle.isAborted else { return }
            do {
                let value = try operation(handle)
                attempt.complete(.success(value))
            } catch {
                attempt.complete(.failure(error))
            }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                attempt.install(continuation, timeout: timeout, timeoutError: timeoutError)
            }
        } onCancel: {
            attempt.abort(with: CancellationError())
        }
    }
}

/// MainActor owns selection and notifications; only stable UID is persisted.
/// Resolving a missing explicit selection never opens a different microphone.
@MainActor
final class AudioDeviceManager: ObservableObject {
    nonisolated private static let queryQueue = DispatchQueue(label: "dev.voicehelper.audio-devices", qos: .userInitiated)
    @Published private(set) var snapshot = AudioInputSnapshot()
    private var hasRefreshed = false
    @Published private(set) var activeInput: AudioInputDevice?
    @Published private(set) var isSleeping = false
    @Published private(set) var error: String?
    @Published var selectedUID: String {
        didSet {
            if persistSelection { UserDefaults.standard.set(selectedUID, forKey: "microphoneUID") }
            if oldValue != selectedUID, activeInput != nil { onInterruption?(.inputChanged) }
        }
    }
    var onInterruption: ((AudioInterruption) -> Void)?
    var acceptsInitialConfiguration: (() -> Bool)?
    private let syncInventory: () throws -> AudioInputSnapshot
    private let backgroundInventory: (@Sendable () throws -> AudioInputSnapshot)?
    private let refreshTimeout: TimeInterval
    private let persistSelection: Bool
    private let monitor: Bool
    private let workspaceCenter: NotificationCenter
    private var workspaceObservers: [NSObjectProtocol] = []
    private var properties: [AudioPropertyObservation] = []
    private var observedIDs: [AudioDeviceID]?
    private var refreshTask: Task<Void, Never>?
    private var refreshQueued = false
    private var stopped = false

    init(monitor: Bool = true, persistSelection: Bool = true, selectedUID: String? = nil,
         refreshTimeout: TimeInterval = 2,
         workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         backgroundInventory: (@Sendable () throws -> AudioInputSnapshot)? = nil,
         inventory: (() throws -> AudioInputSnapshot)? = nil) {
        self.monitor = monitor; self.persistSelection = persistSelection
        self.refreshTimeout = refreshTimeout
        self.workspaceCenter = workspaceCenter
        if let inventory {
            self.syncInventory = inventory
            self.backgroundInventory = backgroundInventory
        } else {
            let live = backgroundInventory ?? { try CoreAudioInputs.snapshot() }
            self.syncInventory = live
            self.backgroundInventory = live
        }
        self.selectedUID = selectedUID ?? (persistSelection ? UserDefaults.standard.string(forKey: "microphoneUID") ?? "" : "")
        lastPhysicalUID = persistSelection ? UserDefaults.standard.string(forKey: "lastPhysicalMicrophoneUID") : nil
        if self.backgroundInventory != nil {
            if monitor { observeProperties() }
            scheduleRefresh()
        } else {
            refresh()
            if monitor { observeProperties() }
        }
        for (name, sleeping) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            workspaceObservers.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.stopped else { return }
                    self.isSleeping = sleeping
                    if sleeping { self.onInterruption?(.systemSleep) }
                    else if self.backgroundInventory != nil { self.scheduleRefresh() }
                    else { self.refresh() }
                }
            })
        }
    }

    deinit { for token in workspaceObservers { workspaceCenter.removeObserver(token) } }

    /// The last physical microphone used in Auto, for when a virtual device
    /// takes over the system default.
    private(set) var lastPhysicalUID: String?

    /// An explicit choice (even a virtual device) is always respected; an
    /// empty selection means Auto.
    var currentInput: AudioInputDevice? {
        if let activeInput { return activeInput }
        guard selectedUID.isEmpty else { return snapshot.inputs.first { $0.uid == selectedUID } }
        return snapshot.automaticInput(lastPhysicalUID: lastPhysicalUID).input
    }

    /// Auto skipped a virtual system default.
    var autoSubstituted: Bool { selectedUID.isEmpty && snapshot.automaticInput(lastPhysicalUID: lastPhysicalUID).substituted }

    func refresh() {
        guard !stopped else { return }
        do {
            applySnapshot(try syncInventory())
        } catch {
            applyRefreshFailure()
        }
    }

    func refreshAsync() async {
        guard !stopped else { return }
        guard let backgroundInventory else { refresh(); return }
        do {
            let next = try await AudioHardwareDeadline.run(
                timeout: refreshTimeout,
                on: Self.queryQueue,
                operation: { _ in try backgroundInventory() }
            )
            guard !stopped else { return }
            applySnapshot(next)
        } catch is CancellationError {
            return
        } catch {
            guard !stopped else { return }
            applyRefreshFailure(keepSnapshotOnTimeout: error as? AudioRecorder.RecorderError == .timeout)
        }
    }

    func scheduleRefresh() {
        guard !stopped else { return }
        guard backgroundInventory != nil else { refresh(); return }
        if refreshTask != nil {
            refreshQueued = true
            return
        }
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.refreshQueued = false
                await self.refreshAsync()
            } while !Task.isCancelled && !self.stopped && self.refreshQueued
            self.refreshTask = nil
        }
    }

    private func applySnapshot(_ next: AudioInputSnapshot) {
        hasRefreshed = true
        let previous = activeInput
        snapshot = next; error = nil
        if monitor { observeProperties() }
        guard let previous else { return }
        guard let current = next.inputs.first(where: { $0.uid == previous.uid && $0.id == previous.id }) else {
            onInterruption?(.deviceUnavailable); return
        }
        // Capture stays bound to the device it started on, so a new system
        // default (a virtual audio device or headset taking over) applies
        // to the next dictation instead of discarding this one.
        if current.sampleRate != previous.sampleRate || current.channels != previous.channels {
            if ProcessInfo.processInfo.environment["VH_AUDIO_TRACE"] == "1" {
                log("audio input configuration: \(previous.sampleRate)/\(previous.channels) -> \(current.sampleRate)/\(current.channels)")
            }
            if acceptsInitialConfiguration?() == true { activeInput = current }
            else { onInterruption?(.configurationChanged) }
        }
    }

    private func applyRefreshFailure(keepSnapshotOnTimeout: Bool = false) {
        hasRefreshed = true
        self.error = String(localized: "Microphones could not be refreshed. Check audio devices and try again.")
        if !keepSnapshotOnTimeout { snapshot = .init() }
        if activeInput != nil { onInterruption?(.deviceUnavailable) }
    }

    func beginUse() throws -> AudioInputDevice {
        guard !isSleeping, !stopped else { throw AudioRecorder.RecorderError.unavailable }
        refresh()
        return try activateCurrentInput()
    }

    func beginUseAsync() async throws -> AudioInputDevice {
        guard !isSleeping, !stopped else { throw AudioRecorder.RecorderError.unavailable }
        guard let backgroundInventory else { return try beginUse() }
        let next: AudioInputSnapshot
        do {
            next = try await AudioHardwareDeadline.run(
                timeout: refreshTimeout,
                on: Self.queryQueue,
                operation: { _ in try backgroundInventory() }
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let recorderError as AudioRecorder.RecorderError {
            applyRefreshFailure(keepSnapshotOnTimeout: recorderError == .timeout)
            throw recorderError
        } catch {
            applyRefreshFailure()
            throw AudioRecorder.RecorderError.unavailable
        }
        guard !isSleeping, !stopped else { throw AudioRecorder.RecorderError.unavailable }
        applySnapshot(next)
        return try activateCurrentInput()
    }

    // An empty snapshot before the first Core Audio response means "unknown".
    var isInputUnavailable: Bool { hasRefreshed && (error != nil || usableInput == nil) }

    private var usableInput: AudioInputDevice? {
        guard let input = currentInput, input.sampleRate.isFinite, input.sampleRate > 0, input.channels > 0 else { return nil }
        return input
    }

    private func activateCurrentInput() throws -> AudioInputDevice {
        guard let input = usableInput else { throw AudioRecorder.RecorderError.unavailable }
        activeInput = input
        if !input.isVirtual, input.transport != nil {
            lastPhysicalUID = input.uid
            if persistSelection { UserDefaults.standard.set(input.uid, forKey: "lastPhysicalMicrophoneUID") }
        }
        return input
    }
    func endUse() { activeInput = nil }

    func shutdown() {
        stopped = true; activeInput = nil; onInterruption = nil; acceptsInitialConfiguration = nil
        refreshTask?.cancel(); refreshTask = nil; refreshQueued = false
        properties.removeAll()
        for token in workspaceObservers { workspaceCenter.removeObserver(token) }
        workspaceObservers.removeAll()
    }

    private func observeProperties() {
        let ids = snapshot.inputs.map(\.id)
        guard observedIDs != ids else { return }
        observedIDs = ids
        properties.removeAll()
        func observe(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
            if let token = AudioPropertyObservation(id: id, selector: selector, scope: scope, changed: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.backgroundInventory != nil { self.scheduleRefresh() }
                    else { self.refresh() }
                }
            }) { properties.append(token) }
        }
        observe(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        observe(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
        for input in snapshot.inputs {
            observe(input.id, kAudioDevicePropertyDeviceIsAlive)
            observe(input.id, kAudioDevicePropertyNominalSampleRate)
            observe(input.id, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
        }
    }
}

private final class AudioPropertyObservation {
    let id: AudioObjectID
    var address: AudioObjectPropertyAddress
    let block: AudioObjectPropertyListenerBlock
    init?(id: AudioObjectID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, changed: @escaping () -> Void) {
        self.id = id
        address = .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        block = { _, _ in changed() }
        guard AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr else { return nil }
    }
    deinit { AudioObjectRemovePropertyListenerBlock(id, &address, .main, block) }
}

enum CoreAudioInputs {
    enum ReadError: Error { case unavailable }
    nonisolated private static let snapshotQueue = DispatchQueue(label: "dev.voicehelper.audio-snapshot", qos: .userInitiated)

    static func snapshotAsync(timeout: TimeInterval = 3) async throws -> AudioInputSnapshot {
        try await AudioHardwareDeadline.run(timeout: timeout, on: snapshotQueue) { _ in
            try snapshot()
        }
    }

    static func snapshot() throws -> AudioInputSnapshot {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { throw ReadError.unavailable }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { throw ReadError.unavailable }
        let inputs = ids.compactMap { id -> AudioInputDevice? in
            let channels = inputChannelCount(id)
            guard channels > 0, isDeviceAlive(id),
                  let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return .init(id: id, uid: uid, name: name, sampleRate: scalar(id, kAudioDevicePropertyNominalSampleRate, initial: Double(0)), channels: channels,
                         transport: scalar(id, kAudioDevicePropertyTransportType, initial: UInt32(kAudioDeviceTransportTypeUnknown)))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return .init(inputs: inputs, defaultID: scalar(system, kAudioHardwarePropertyDefaultInputDevice, initial: AudioDeviceID(0)))
    }

    static func isDeviceAlive(_ id: AudioObjectID) -> Bool {
        scalar(id, kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0)) != 0
    }

    static func inputChannelCount(_ id: AudioObjectID) -> UInt32 {
        channelCount(id)
    }
    private static func scalar<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) -> T {
        var value = initial, size = UInt32(MemoryLayout<T>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, bytes.baseAddress!)
        }
        return status == noErr ? value : initial
    }
    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    private static func channelCount(_ id: AudioObjectID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + $1.mNumberChannels }
    }
}
