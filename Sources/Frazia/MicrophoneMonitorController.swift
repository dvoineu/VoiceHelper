import Foundation

/// Owns the microphone level monitor and 5-second test lifecycle, isolating
/// `MicLevelTracker`, permission-wait cancellation, auto-stop timing, and
/// interruption cleanup from `AppState`'s dictation state machine.
@MainActor
final class MicrophoneMonitorController {
    struct State: Equatable {
        var isTesting: Bool = false
        var level: Float = 0
        var message: String = ""
        var verdict: MicLevelVerdict = .quiet
    }

    private(set) var state = State()
    private let recorder: any AudioRecording
    private let audioDevices: AudioDeviceManager
    private let requestMicrophone: () async -> Bool
    private let onInterruption: (AudioInterruption) -> Void
    private let onStateChange: (State) -> Void

    private var tracker = MicLevelTracker()
    private var activeID: UUID?
    private var work: Task<Void, Never>?

    init(
        recorder: any AudioRecording,
        audioDevices: AudioDeviceManager,
        requestMicrophone: @escaping () async -> Bool,
        onInterruption: @escaping (AudioInterruption) -> Void,
        onStateChange: @escaping (State) -> Void
    ) {
        self.recorder = recorder
        self.audioDevices = audioDevices
        self.requestMicrophone = requestMicrophone
        self.onInterruption = onInterruption
        self.onStateChange = onStateChange
    }

    var isTesting: Bool { state.isTesting }

    func startMonitor(canStart: () -> Bool) {
        startCapture(duration: nil, canStart: canStart)
    }

    func startTest(duration: TimeInterval = 5, canStart: () -> Bool) {
        startCapture(duration: duration, canStart: canStart)
    }

    func stop() {
        guard state.isTesting else { return }
        activeID = nil
        work?.cancel()
        work = nil
        recorder.cancel()
        recorder.onLevel = nil
        recorder.onChunk = nil
        recorder.onInterruption = nil
        audioDevices.endUse()
        updateState {
            $0.isTesting = false
            $0.level = 0
            $0.verdict = .quiet
            $0.message = String(localized: "Microphone test stopped. Audio discarded.")
        }
    }

    @discardableResult
    func handleInterruption(_ reason: AudioInterruption) -> Bool {
        guard state.isTesting else { return false }
        stop()
        updateState { $0.message = reason.message }
        return true
    }

    func waitForWork() async {
        await work?.value
    }

    private func startCapture(duration: TimeInterval?, canStart: () -> Bool) {
        guard canStart(), !state.isTesting else { return }
        let id = UUID()
        let now = Date()
        activeID = id
        tracker = MicLevelTracker(startedAt: now)
        updateState {
            $0.isTesting = true
            $0.level = 0
            $0.verdict = .quiet
            $0.message = duration == nil ? "" : String(localized: "Speak to check the input level. Audio is discarded after five seconds.")
        }
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let granted = await requestMicrophone()
                try Task.checkCancellation()
                guard activeID == id else { return }
                guard granted else {
                    throw AudioRecorder.RecorderError.startFailed(
                        String(localized: "Microphone access is denied. Enable it in System Settings → Privacy → Microphone.")
                    )
                }
                let selectedDevice = try await audioDevices.beginUseAsync()
                try Task.checkCancellation()
                guard activeID == id else { return }
                recorder.inputDeviceID = selectedDevice.id
                recorder.onChunk = nil
                recorder.onLevel = { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeID == id else { return }
                        let timestamp = Date()
                        self.tracker.push(value, at: timestamp)
                        let nextVerdict = self.tracker.verdict(at: timestamp)
                        self.updateState {
                            $0.level = value
                            if nextVerdict != $0.verdict { $0.verdict = nextVerdict }
                        }
                    }
                }
                recorder.onInterruption = { [weak self] reason in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeID == id else { return }
                        self.onInterruption(reason)
                    }
                }
                try await recorder.startAsync()
                try Task.checkCancellation()
                guard activeID == id else { return }
                if let duration {
                    try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                    guard activeID == id else { return }
                    stop()
                    updateState {
                        $0.message = String(localized: "Microphone test finished. Audio discarded.")
                    }
                } else {
                    while !Task.isCancelled, activeID == id {
                        try await Task.sleep(nanoseconds: 250_000_000)
                        guard activeID == id else { return }
                        let nextVerdict = tracker.verdict(at: Date())
                        if nextVerdict != state.verdict {
                            updateState { $0.verdict = nextVerdict }
                        }
                    }
                }
            } catch is CancellationError {
            } catch {
                guard activeID == id else { return }
                stop()
                updateState { $0.message = error.localizedDescription }
            }
        }
    }

    private func updateState(_ mutate: (inout State) -> Void) {
        mutate(&state)
        onStateChange(state)
    }
}
