import AppKit

/// Exactly one terminal outcome wins: acknowledged termination or expiry.
/// Native drain alone must not disable the process deadline.
/// The production expiry action uses _exit: never run C++ static destructors
/// while an uncooperative native worker may still be using the runtime.
final class ShutdownCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let timeout: TimeInterval
    private var started = false
    private var finished = false
    private var delivered = false
    private var timer: DispatchWorkItem?

    init(timeout: TimeInterval = 3) { self.timeout = timeout }

    func start(drain: (@escaping @Sendable () -> Void) -> Void,
               completed: @escaping @Sendable () -> Void,
               expired: @escaping @Sendable () -> Void) {
        let deadline = DispatchWorkItem { [weak self] in
            if self?.finish() == true { expired() }
        }
        guard lock.withLock({
            guard !started else { return false }
            started = true
            timer = deadline
            return true
        }) else { return }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout, execute: deadline)
        drain { [weak self] in
            if self?.didDrain() == true { completed() }
        }
    }

    /// Keep the hard deadline alive through AppKit's modal termination loop.
    /// Draining native work alone does not prove the process can terminate.
    func acknowledgeTermination() { _ = finish() }

    private func didDrain() -> Bool {
        lock.withLock {
            guard !finished, !delivered else { return false }
            delivered = true
            return true
        }
    }

    private func finish() -> Bool {
        lock.withLock {
            guard !finished else { return false }
            finished = true
            timer?.cancel()
            timer = nil
            return true
        }
    }
}

enum TerminationReplyScheduler {
    static func schedule(_ reply: @escaping @MainActor @Sendable () -> Void) {
        // terminateLater runs NSModalPanelRunLoopMode. A main-queue block can
        // remain pending when terminate() was called inside a main-actor task.
        RunLoop.main.perform(inModes: [.modalPanel, .default, .eventTracking]) {
            MainActor.assumeIsolated { reply() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}
