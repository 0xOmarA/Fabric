import Synchronization

/// A one-way switch that a concurrent task flips and a test reads, for asserting that something has not
/// happened yet.
final class Flag: Sendable {
    /// The switch.
    private let state = Mutex(false)

    /// Flips the switch on.
    func raise() {
        state.withLock { $0 = true }
    }

    /// Whether the switch was flipped.
    var isRaised: Bool {
        state.withLock { $0 }
    }
}
