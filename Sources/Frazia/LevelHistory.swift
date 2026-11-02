import Combine
import Foundation

/// Fixed-size history of input levels, oldest first. Pure value for tests.
struct LevelRing: Equatable {
    let capacity: Int
    private var storage: [Float]
    private var next = 0

    init(capacity: Int = 24) {
        self.capacity = max(1, capacity)
        storage = Array(repeating: 0, count: self.capacity)
    }

    mutating func push(_ value: Float) {
        storage[next] = min(1, max(0, value.isFinite ? value : 0))
        next = (next + 1) % capacity
    }

    mutating func reset() {
        storage = Array(repeating: 0, count: capacity); next = 0
    }

    /// Oldest to newest.
    var values: [Float] { Array(storage[next...] + storage[..<next]) }
}

/// The overlay's waveform source. Separate from AppState so ~30 Hz level
/// updates redraw only the waveform, never the menu or the settings window.
@MainActor
final class LevelHistory: ObservableObject {
    @Published private(set) var values: [Float]
    private var ring: LevelRing
    private var lastPush = Date.distantPast
    private let interval: TimeInterval

    init(capacity: Int = 24, interval: TimeInterval = 1.0 / 30) {
        ring = LevelRing(capacity: capacity); values = ring.values; self.interval = interval
    }

    func push(_ value: Float, at now: Date = Date()) {
        guard now.timeIntervalSince(lastPush) >= interval else { return }
        lastPush = now
        ring.push(value); values = ring.values
    }

    func reset() {
        ring.reset(); values = ring.values; lastPush = .distantPast
    }
}
