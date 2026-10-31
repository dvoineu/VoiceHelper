import CoreAudio
import XCTest
@testable import VoiceHelper

final class MicrophoneAutoTests: XCTestCase {
    private func device(_ id: AudioDeviceID, _ uid: String, _ transport: UInt32?) -> AudioInputDevice {
        AudioInputDevice(id: id, uid: uid, name: uid, sampleRate: 48000, channels: 1, transport: transport)
    }
    private lazy var builtIn = device(1, "built-in", kAudioDeviceTransportTypeBuiltIn)
    private lazy var usb = device(2, "usb", kAudioDeviceTransportTypeUSB)
    private lazy var blackHole = device(3, "blackhole", kAudioDeviceTransportTypeVirtual)
    private lazy var aggregate = device(4, "aggregate", kAudioDeviceTransportTypeAggregate)

    func testTransportClassification() {
        XCTAssertTrue(blackHole.isVirtual)
        XCTAssertTrue(aggregate.isVirtual)
        XCTAssertTrue(device(5, "unknown", kAudioDeviceTransportTypeUnknown).isVirtual)
        XCTAssertFalse(usb.isVirtual)
        XCTAssertTrue(builtIn.isBuiltIn)
        // Fixtures without a transport count as physical.
        XCTAssertFalse(device(6, "fixture", nil).isVirtual)
        XCTAssertTrue(blackHole.displayName.contains("blackhole"))
        XCTAssertNotEqual(blackHole.displayName, blackHole.name)
        XCTAssertEqual(usb.displayName, usb.name)
    }

    func testAutoKeepsAPhysicalSystemDefault() {
        let snapshot = AudioInputSnapshot(inputs: [builtIn, usb, blackHole], defaultID: usb.id)
        let pick = snapshot.automaticInput(lastPhysicalUID: "built-in")
        XCTAssertEqual(pick.input, usb)
        XCTAssertFalse(pick.substituted)
    }

    func testAutoSkipsAVirtualDefaultForTheLastPhysicalMicrophone() {
        let snapshot = AudioInputSnapshot(inputs: [builtIn, usb, blackHole], defaultID: blackHole.id)
        let pick = snapshot.automaticInput(lastPhysicalUID: "usb")
        XCTAssertEqual(pick.input, usb)
        XCTAssertTrue(pick.substituted)
    }

    func testAutoFallsBackToBuiltInThenAnyPhysical() {
        var snapshot = AudioInputSnapshot(inputs: [usb, builtIn, blackHole], defaultID: blackHole.id)
        XCTAssertEqual(snapshot.automaticInput(lastPhysicalUID: "gone").input, builtIn)
        snapshot.inputs = [aggregate, usb, blackHole]
        XCTAssertEqual(snapshot.automaticInput(lastPhysicalUID: nil).input, usb)
    }

    func testAutoUsesTheVirtualDefaultWhenNothingElseExists() {
        let snapshot = AudioInputSnapshot(inputs: [blackHole, aggregate], defaultID: blackHole.id)
        let pick = snapshot.automaticInput(lastPhysicalUID: nil)
        XCTAssertEqual(pick.input, blackHole)
        XCTAssertFalse(pick.substituted)
    }

    @MainActor
    func testExplicitVirtualChoiceIsRespected() throws {
        let snapshot = AudioInputSnapshot(inputs: [builtIn, blackHole], defaultID: builtIn.id)
        let manager = AudioDeviceManager(monitor: false, persistSelection: false, selectedUID: "blackhole",
                                         workspaceCenter: NotificationCenter(), inventory: { snapshot })
        XCTAssertEqual(manager.currentInput, blackHole)
        XCTAssertFalse(manager.autoSubstituted)
        manager.shutdown()
    }

    @MainActor
    func testEmptySelectionMeansAutoAndRemembersThePhysicalMicrophone() throws {
        var snapshot = AudioInputSnapshot(inputs: [builtIn, usb, blackHole], defaultID: usb.id)
        let manager = AudioDeviceManager(monitor: false, persistSelection: false, selectedUID: "",
                                         workspaceCenter: NotificationCenter(), inventory: { snapshot })
        XCTAssertEqual(try manager.beginUse(), usb)
        manager.endUse()
        XCTAssertEqual(manager.lastPhysicalUID, "usb")
        // A meeting app makes its virtual device the default.
        snapshot.defaultID = blackHole.id
        manager.refresh()
        XCTAssertEqual(manager.currentInput, usb)
        XCTAssertTrue(manager.autoSubstituted)
        manager.shutdown()
    }

    func testMicrophoneNoticeOnlyForNonObviousInputs() {
        XCTAssertNil(AppState.microphoneNotice(input: builtIn, previous: builtIn, substituted: false))
        XCTAssertNil(AppState.microphoneNotice(input: builtIn, previous: nil, substituted: false))
        XCTAssertNotNil(AppState.microphoneNotice(input: usb, previous: usb, substituted: false))
        XCTAssertNotNil(AppState.microphoneNotice(input: builtIn, previous: usb, substituted: false))
        XCTAssertNotNil(AppState.microphoneNotice(input: blackHole, previous: nil, substituted: false))
        XCTAssertNotNil(AppState.microphoneNotice(input: builtIn, previous: builtIn, substituted: true))
    }

    func testSilenceHintNamesTheInput() {
        XCTAssertNil(AppState.inputHint(nil))
        XCTAssertTrue(AppState.inputHint(usb)?.contains("usb") ?? false)
        let virtualHint = AppState.inputHint(blackHole) ?? ""
        XCTAssertTrue(virtualHint.contains("blackhole"))
        XCTAssertGreaterThan(virtualHint.count, AppState.inputHint(usb)?.count ?? 0)
    }

    func testOrderedForPickerPlacesPhysicalDevicesBeforeVirtual() {
        let snapshot = AudioInputSnapshot(inputs: [blackHole, usb, aggregate, builtIn], defaultID: builtIn.id)
        XCTAssertEqual(snapshot.orderedForPicker, [usb, builtIn, blackHole, aggregate])
    }

    func testMicLevelVerdictAndTrackerThresholds() {
        XCTAssertEqual(MicLevelVerdict(peak: 0.0, silentFor: 1.5), .quiet)
        XCTAssertEqual(MicLevelVerdict(peak: 0.01, silentFor: 2.0), .silent)
        XCTAssertEqual(MicLevelVerdict(peak: 0.14, silentFor: 0.0), .quiet)
        XCTAssertEqual(MicLevelVerdict(peak: 0.15, silentFor: 0.0), .good)
        XCTAssertEqual(MicLevelVerdict(peak: 0.85, silentFor: 0.0), .good)
        XCTAssertEqual(MicLevelVerdict(peak: 0.86, silentFor: 0.0), .loud)

        let t0 = Date(timeIntervalSince1970: 1000)
        var tracker = MicLevelTracker(startedAt: t0)
        tracker.push(0.01, at: t0)
        XCTAssertEqual(tracker.verdict(at: t0), .quiet)
        let t1 = t0.addingTimeInterval(2.1)
        tracker.push(0.01, at: t1)
        XCTAssertEqual(tracker.verdict(at: t1), .silent)
        let t2 = t0.addingTimeInterval(2.2)
        tracker.push(0.35, at: t2)
        XCTAssertEqual(tracker.verdict(at: t2), .good)
        let t3 = t0.addingTimeInterval(2.3)
        tracker.push(0.90, at: t3)
        XCTAssertEqual(tracker.verdict(at: t3), .loud)
    }
}
