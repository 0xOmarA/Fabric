internal import Synchronization

/// A viewer can join a download already queued for a tile. Carry that new interest
/// to the waiting exchange without cancelling the transfer or asking twice.
package final class DownloadOpening: Sendable, Hashable {
    private enum State: Sendable {
        case pending
        case waiting(@Sendable () -> Void)
        case opened
    }

    private let state = Mutex<State>(.pending)

    /// One signal per shared fetch, including any retries of its exchange.
    package init() {}

    /// The reader asked to open the file. Repeated opens have no further effect.
    package func open() {
        let notify = state.withLock { state -> (@Sendable () -> Void)? in
            defer { state = .opened }
            if case .waiting(let notify) = state { return notify }
            return nil
        }
        notify?()
    }

    /// A fetch has at most one exchange waiting for admission. A retry replaces its
    /// predecessor. An open before registration also promotes this attempt.
    package func whenOpened(_ notify: @escaping @Sendable () -> Void) {
        let opened = state.withLock { state in
            if case .opened = state { return true }
            state = .waiting(notify)
            return false
        }
        if opened { notify() }
    }

    package static func == (lhs: DownloadOpening, rhs: DownloadOpening) -> Bool { lhs === rhs }

    package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
