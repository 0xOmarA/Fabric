import FabricStore
import Foundation
import Synchronization

/// Holds a reader pool's only connection inside an open read until the test releases it, so the engine's next
/// snapshot waits at a point the test chose while events queue behind it.
final class ReaderHold: Sendable {
    /// Whether the holding read has started.
    private let started = Mutex(false)
    /// Signalled once to end the holding read.
    private let gate = DispatchSemaphore(value: 0)
    /// The task running the holding read.
    private let task = Mutex<Task<Void, any Error>?>(nil)

    /// A hold that has not started.
    init() {}

    /// Whether the holding read is open now.
    var isHolding: Bool {
        started.withLock { $0 }
    }

    /// Opens a read on `readers` that blocks its connection until `release()`.
    func start(on readers: ReaderPool) {
        let task = Task { [self] in
            _ = try await readers.read { _ throws(StoreFailure) in
                self.started.withLock { $0 = true }
                self.gate.wait()
            }
        }
        self.task.withLock { $0 = task }
    }

    /// Ends the holding read and waits for it to close.
    func release() async throws {
        gate.signal()
        let task = task.withLock { $0 }
        try await task?.value
    }
}
