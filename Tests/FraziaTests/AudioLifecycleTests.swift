import XCTest
import AppKit
import AVFoundation
import Combine
@testable import Frazia

final class AudioLifecycleTests: XCTestCase {
    @MainActor
    func testExpiredTargetKeepsTextAndCannotRetargetNextDictation() async {
        let stalled = MicrophonePermissionGate()
        var captures = 0
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in "recoverable" }, captureInsertionTarget: {
                captures += 1
                if captures == 1 {
                    _ = await stalled.wait() // simulates AX ignoring cancellation
                    return .manual(.secureField)
                }
                return .manual(.notEditable)
            }, targetCaptureTimeout: .milliseconds(100), sessionStore: temporaryStore())
        defer { stalled.resume(false); state.shutdown() }
        await runDictation(state)
        XCTAssertTrue(stalled.waiting)
        XCTAssertEqual(state.dictations.latest?.bestText, "recoverable")
        XCTAssertEqual(state.dictations.latest?.insertionOutcome, .requiresManualCopy(.unknownTarget))
        state.startDictation()
        await state.waitForStartup()
        stalled.resume(true)
        state.finishDictation()
        await state.waitForCompletion()
        XCTAssertEqual(state.dictations.latest?.insertionOutcome, .requiresManualCopy(.notEditable))
    }

    @MainActor
    func testEscapeDuringTargetWaitReleasesSessionWithoutInsertion() async {
        let stalled = MicrophonePermissionGate()
        let recognized = expectation(description: "recognition completed with AX blocked")
        let state = AppState(recorder: EpicRecorder(), requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in recognized.fulfill(); return "cancelled" },
            insertText: { _, _, _, _, _ in XCTFail("Cancelled session inserted"); return .inserted },
            captureInsertionTarget: { _ = await stalled.wait(); return .manual(.unknownTarget) },
            sessionStore: temporaryStore())
        state.startDictation()
        state.finishDictation()
        await fulfillment(of: [recognized], timeout: 2)
        state.cancelDictation()
        await state.waitForCompletion()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(stalled.waiting)
        stalled.resume(true)
        state.shutdown()
    }

    @MainActor
    func testStopAndRecognitionDoNotWaitForSlowTarget() async {
        let recorder = LifecycleRecorder()
        let searching = expectation(description: "target capture started")
        let started = expectation(description: "microphone started")
        recorder.onStart = { started.fulfill() }
        var targetReady = false
        var stoppedBeforeTarget = false
        var stopRequested: ContinuousClock.Instant?
        recorder.onStop = {
            stoppedBeforeTarget = !targetReady
            if let stopRequested { print("STOP_WHILE_TARGET_PENDING \(stopRequested.duration(to: .now))") }
        }
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in
                XCTAssertFalse(recorder.running)
                XCTAssertFalse(targetReady, "Only delivery should wait for the editor")
                return "test"
            }, insertText: { _, _, _, target, _ in
                guard case .manual(.notEditable) = target else { XCTFail("Expected original target"); return .failed(.unknownTarget) }
                return .requiresManualCopy(.notEditable)
            }, captureInsertionTarget: {
                searching.fulfill()
                try? await Task.sleep(for: .milliseconds(800))
                targetReady = true
                return .manual(.notEditable)
            }, sessionStore: temporaryStore())
        defer { state.shutdown() }
        state.startDictation()
        await fulfillment(of: [searching, started], timeout: 2)
        stopRequested = .now
        state.finishDictation()
        await state.waitForCompletion()
        XCTAssertTrue(stoppedBeforeTarget)
        XCTAssertEqual(recorder.stops, 1)
        XCTAssertEqual(state.dictations.latest?.bestText, "test")
    }

    @MainActor
    func testInitialBluetoothNegotiationAllowedOnlyBeforeAnyCapturedFrames() throws {
        var input = AudioInputDevice(id: 12, uid: "built-in", name: "Public Bluetooth fixture", sampleRate: 24000, channels: 1)
        let manager = AudioDeviceManager(monitor: false, persistSelection: false, inventory: { .init(inputs: [input], defaultID: 12) })
        var beforeFirstFrame = true, events: [AudioInterruption] = []
        manager.acceptsInitialConfiguration = { beforeFirstFrame }
        manager.onInterruption = { events.append($0) }
        _ = try manager.beginUse()
        input = .init(id: 12, uid: "built-in", name: "Public Bluetooth fixture", sampleRate: 48000, channels: 1)
        manager.refresh(); XCTAssertTrue(events.isEmpty); XCTAssertEqual(manager.activeInput?.sampleRate, 48000)
        beforeFirstFrame = false
        input = .init(id: 12, uid: "built-in", name: "Public Bluetooth fixture", sampleRate: 24000, channels: 1)
        manager.refresh(); XCTAssertEqual(events, [.configurationChanged]); manager.shutdown()
    }
    @MainActor
    func testStopWithUndeliveredAudioFailureNeverRecognizesOrInserts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh10-stop-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root)
        let recorder = LifecycleRecorder(); recorder.stopFailure = .configurationChanged
        var recognized = false
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in recognized = true; return "must not run" }, sessionStore: store)
        state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
        await store.flush(); let rows = try await store.list()
        XCTAssertFalse(recognized); XCTAssertEqual(state.phase, .idle)
        XCTAssertEqual(rows.first?.status, .interrupted); XCTAssertEqual(rows.first?.audioBytes, 32000)
        state.shutdown()
    }

    @MainActor
    func testRateAndChannelChangesInterruptActiveInput() throws {
        var input = Self.input()
        var snapshot = AudioInputSnapshot(inputs: [input], defaultID: 12)
        let manager = AudioDeviceManager(monitor: false, persistSelection: false, inventory: { snapshot })
        var events: [AudioInterruption] = []; manager.onInterruption = { events.append($0); manager.endUse() }
        _ = try manager.beginUse()
        input = .init(id: 12, uid: "built-in", name: "Public fixture", sampleRate: 44100, channels: 1)
        snapshot.inputs = [input]; manager.refresh(); XCTAssertEqual(events, [.configurationChanged])
        _ = try manager.beginUse(); events.removeAll()
        snapshot.inputs = [.init(id: 12, uid: "built-in", name: "Public fixture", sampleRate: 44100, channels: 2)]
        manager.refresh(); XCTAssertEqual(events, [.configurationChanged]); manager.shutdown()
    }
    @MainActor
    func testMicrophoneTestNeverStartsAfterPermissionWaitWasCancelled() async {
        let gate = MicrophonePermissionGate()
        let recorder = LifecycleRecorder()
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, inventory: { .init(inputs: [Self.input()], defaultID: 12) })
        let state = AppState(recorder: recorder, requestMicrophone: { await gate.wait() }, systemIntegration: false, audioDevices: devices)
        state.startMicrophoneTest()
        while !gate.waiting { await Task.yield() }
        state.stopMicrophoneTest(); gate.resume(true)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(recorder.starts, 0); XCTAssertFalse(state.isTestingMicrophone)
        state.shutdown()
    }

    @MainActor
    func testStartingDictationRevokesLevelTestCallbacksWithoutCreatingTestHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh10-meter-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root)
        let recorder = LifecycleRecorder()
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, inventory: { .init(inputs: [Self.input()], defaultID: 12) })
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false, audioDevices: devices, sessionStore: store)
        state.startMicrophoneTest()
        while !recorder.running { await Task.yield() }
        let staleLevel = recorder.onLevel, staleError = recorder.onInterruption
        let before = try await store.list(); XCTAssertTrue(before.isEmpty)
        state.startDictation(); await state.waitForStartup()
        staleLevel?(0.9); staleError?(.conversionFailed)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(state.isTestingMicrophone); XCTAssertEqual(state.microphoneTestLevel, 0)
        XCTAssertEqual(state.phase, .recording); XCTAssertTrue(recorder.running)
        state.cancelDictation(); state.shutdown()
    }

    @MainActor
    func testSleepDuringPendingStartCannotOpenMicrophoneAfterWake() async {
        let center = NotificationCenter(), gate = MicrophonePermissionGate(), recorder = LifecycleRecorder()
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, workspaceCenter: center,
            inventory: { .init(inputs: [Self.input()], defaultID: 12) })
        let state = AppState(recorder: recorder, requestMicrophone: { await gate.wait() }, systemIntegration: false, audioDevices: devices)
        state.startDictation()
        while !gate.waiting { await Task.yield() }
        state.finishDictation()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        for _ in 0..<100 where state.phase != .idle { await Task.yield() }
        center.post(name: NSWorkspace.didWakeNotification, object: nil); gate.resume(true)
        await state.waitForStartup(); await state.waitForCompletion()
        XCTAssertEqual(state.phase, .idle); XCTAssertEqual(recorder.starts, 0)
        state.shutdown()
    }

    @MainActor
    func testWakeRechecksPermissionAndDoesNotResumeAutomatically() async {
        let center = NotificationCenter(), recorder = LifecycleRecorder()
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, workspaceCenter: center,
            inventory: { .init(inputs: [Self.input()], defaultID: 12) })
        var permission = true
        let state = AppState(recorder: recorder, requestMicrophone: { permission }, systemIntegration: false, audioDevices: devices)
        state.startDictation(); await state.waitForStartup()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        for _ in 0..<100 where state.phase != .idle { await Task.yield() }
        permission = false; center.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<100 where devices.isSleeping { await Task.yield() }
        XCTAssertEqual(recorder.starts, 1)
        state.startDictation(); await state.waitForStartup()
        XCTAssertEqual(state.phase, .idle); XCTAssertEqual(recorder.starts, 1)
        state.shutdown()
    }

    @MainActor
    func testMissingSavedUIDDoesNotOpenAnotherMicrophone() async throws {
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, selectedUID: "missing", inventory: {
            .init(inputs: [Self.input()], defaultID: 12)
        })
        let recorder = LifecycleRecorder()
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false, audioDevices: devices)
        state.startDictation(); await state.waitForStartup()
        XCTAssertEqual(state.phase, .idle); XCTAssertEqual(recorder.starts, 0)
        XCTAssertEqual(devices.selectedUID, "missing"); XCTAssertNil(devices.activeInput)
        state.shutdown()
    }

    @MainActor
    func testTwentySleepWakeCyclesKeepFramesAndPermitNextRecording() async throws {
        let center = NotificationCenter()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh10-cycles-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let devices = AudioDeviceManager(monitor: false, persistSelection: false, workspaceCenter: center,
            inventory: { .init(inputs: [Self.input()], defaultID: 12) })
        let recorder = LifecycleRecorder()
        var permissionChecks = 0, recognized = 0
        let state = AppState(recorder: recorder, requestMicrophone: { permissionChecks += 1; return true }, systemIntegration: false,
            recognize: { _, _ in recognized += 1; return "unexpected" }, audioDevices: devices, sessionStore: store)
        for _ in 0..<20 {
            state.startDictation(); await state.waitForStartup()
            XCTAssertTrue(recorder.running)
            center.post(name: NSWorkspace.willSleepNotification, object: nil)
            for _ in 0..<100 where state.phase != .idle { await Task.yield() }
            XCTAssertEqual(state.phase, .idle); XCTAssertFalse(recorder.running)
            center.post(name: NSWorkspace.didWakeNotification, object: nil)
            for _ in 0..<100 where devices.isSleeping { await Task.yield() }
        }
        await store.flush()
        let rows = try await store.list()
        XCTAssertEqual(rows.count, 20); XCTAssertTrue(rows.allSatisfy { $0.audioBytes == 32000 && $0.status == .interrupted && $0.isPartial })
        XCTAssertEqual(permissionChecks, 20); XCTAssertEqual(recorder.starts, 20); XCTAssertEqual(recognized, 0)
        state.shutdown()
    }

    @MainActor
    func testEveryAudioFailurePreservesPrefixAndRejectsStaleCallback() async throws {
        for reason in [AudioInterruption.deviceUnavailable, .inputChanged, .configurationChanged, .conversionFailed] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh10-error-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
            let recorder = LifecycleRecorder()
            let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
                recognize: { _, _ in XCTFail("Interrupted audio must not be sent automatically"); return "" }, sessionStore: store)
            state.startDictation(); await state.waitForStartup()
            let stale = recorder.onInterruption
            recorder.onInterruption?(reason)
            for _ in 0..<100 where state.phase != .idle { await Task.yield() }
            await store.flush()
            let rows = try await store.list()
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row.audioBytes, 32000); XCTAssertEqual(row.failureCode, reason.code); XCTAssertEqual(row.status, .interrupted)
            state.startDictation(); await state.waitForStartup(); stale?(.conversionFailed)
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(state.phase, .recording); XCTAssertTrue(recorder.running)
            state.cancelDictation(); state.shutdown()
        }
    }

    @MainActor
    func testDefaultInputChangeKeepsRecordingOnBoundDevice() throws {
        var snapshot = AudioInputSnapshot(inputs: [Self.input(), Self.input(id: 13, uid: "usb")], defaultID: 12)
        let manager = AudioDeviceManager(monitor: false, persistSelection: false, inventory: { snapshot })
        var events: [AudioInterruption] = []; manager.onInterruption = { events.append($0) }
        XCTAssertEqual(try manager.beginUse().id, 12)
        snapshot.defaultID = 13; manager.refresh(); XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(manager.activeInput?.id, 12)
        manager.endUse(); XCTAssertEqual(try manager.beginUse().id, 13, "The next dictation follows the new default")
        manager.endUse(); manager.selectedUID = "built-in"; _ = try manager.beginUse(); events.removeAll()
        snapshot.defaultID = 12; manager.refresh(); XCTAssertTrue(events.isEmpty)
        snapshot.inputs = [Self.input(id: 13, uid: "usb")]; manager.refresh()
        XCTAssertEqual(events, [.deviceUnavailable]); manager.shutdown()
    }

    private static func input(id: UInt32 = 12, uid: String = "built-in") -> AudioInputDevice {
        .init(id: id, uid: uid, name: "Public fixture microphone", sampleRate: 48000, channels: 1)
    }
    @MainActor
    func testSleepStopsCaptureAndPreservesPrefixWithoutRecognition() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vh10-sleep-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let recorder = LifecycleRecorder()
        var recognized = false
        let state = AppState(recorder: recorder, requestMicrophone: { true }, systemIntegration: false,
            recognize: { _, _ in recognized = true; return "unexpected" }, sessionStore: store)
        defer { state.shutdown() }
        state.startDictation(); await state.waitForStartup()
        XCTAssertEqual(state.phase, .recording)
        // The workspace observer schedules a MainActor task. Flushing before
        // that task enqueues endFailure can return the still-recording row.
        let stopped = expectation(description: "Sleep interruption enqueued the recording checkpoint")
        let observation = state.$phase.first(where: { $0 == .idle }).sink { _ in stopped.fulfill() }
        defer { observation.cancel() }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        await fulfillment(of: [stopped], timeout: 10)
        await store.flush()
        let rows = try await store.list()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(recorder.running)
        XCTAssertEqual(rows.first?.status, .interrupted)
        XCTAssertEqual(rows.first?.audioBytes, 32000)
        XCTAssertFalse(recognized)
        let reopened = SessionStore(directory: root, retention: .oneDay, keyProvider: FixtureSessionKey())
        let restored = try await reopened.list()
        XCTAssertEqual(restored.first?.id, rows.first?.id)
        XCTAssertEqual(restored.first?.status, .interrupted)
        XCTAssertEqual(restored.first?.audioBytes, 32000)
        XCTAssertTrue(restored.first?.isPartial == true)
    }
}

@MainActor private final class MicrophonePermissionGate {
    private var continuation: CheckedContinuation<Bool, Never>?
    var waiting: Bool { continuation != nil }
    func wait() async -> Bool { await withCheckedContinuation { continuation = $0 } }
    func resume(_ value: Bool) { let next = continuation; continuation = nil; next?.resume(returning: value) }
}

private final class LifecycleRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    var onInterruption: ((AudioInterruption) -> Void)?
    var inputDeviceID: UInt32?
    var running = false
    var starts = 0
    var stopFailure: AudioInterruption?
    var stops = 0
    var onStart: (() -> Void)?
    var onStop: (() -> Void)?
    func start() throws { running = true; starts += 1; onStart?() }
    func stop() -> AudioRecorder.Recording {
        stops += 1
        onStop?()
        defer { running = false }
        return .init(samples: running ? [Float](repeating: 0.1, count: 16000) : [], duration: running ? 1 : 0, interruption: stopFailure)
    }
    func cancel() { running = false }
}
