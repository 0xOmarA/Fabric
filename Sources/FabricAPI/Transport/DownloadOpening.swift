internal import Synchronization

/// Raises the priority of one queued transfer without replacing the request or changing
/// permission to download. An open can follow a scroll even before the ticket is queued.
package final class DownloadOpening: Sendable, Hashable {
    private struct State {
        var priority: RequestPriority = .prefetch
        var notify: (@Sendable (RequestPriority) -> Void)?
    }

    private let state = Mutex(State())
    package init() {}

    package func open() { promote(to: .userInitiated) }

    package func promote(to priority: RequestPriority) {
        let notify = state.withLock { state -> (@Sendable (RequestPriority) -> Void)? in
            guard priority > state.priority else { return nil }
            state.priority = priority
            return state.notify
        }
        notify?(priority)
    }

    package func whenPromoted(_ notify: @escaping @Sendable (RequestPriority) -> Void) {
        let priority = state.withLock { state in
            state.notify = notify
            return state.priority
        }
        if priority > .prefetch { notify(priority) }
    }

    package static func == (lhs: DownloadOpening, rhs: DownloadOpening) -> Bool { lhs === rhs }
    package func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
