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
