import Foundation
@testable import VoiceHelper

/// A recorder that never touches audio hardware.
final class EpicRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var onChunk: ((Data) -> Void)?
    var startCount = 0
    var samples: [Float] = Array(repeating: 0.2, count: 16000)
    func start() throws { startCount += 1 }
    func stop() -> AudioRecorder.Recording { .init(samples: samples, duration: Double(samples.count) / 16000) }
    func cancel() {}
}

/// Runs one complete dictation through an AppState built for tests.
@MainActor
func runDictation(_ state: AppState) async {
    state.startDictation(); await state.waitForStartup(); state.finishDictation(); await state.waitForCompletion()
}

func temporaryStore() -> SessionStore {
    SessionStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("vh-epic-\(UUID())"))
}

func savedRecord(_ text: String?, at seconds: TimeInterval) -> SavedDictation {
    var row = SavedDictation(id: UUID(), createdAt: Date(timeIntervalSince1970: seconds),
                             config: .init(provider: .local, model: "tiny", language: "en"))
    row.text = text
    return row
}
