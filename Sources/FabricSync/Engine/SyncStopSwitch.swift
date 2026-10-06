internal import Synchronization

/// The stop an owner's runtime sets for its sync engine (DC 6.3 step 5; backbone 3.3; attacks R3-PERFORMANCE-01,
/// R3-PERFORMANCE-04, R3-PERFORMANCE-10).
///
/// A yield (`requested`, or the agent's standby check finding the app) never stops a response that is being
/// received or applied, since its server compute is paid: the engine finishes it through the final unit and then
/// returns. A yield that arrives while the request has received no byte cancels the request at once, whatever its
/// timeout profile: nothing yet proves the server is working, and a cancelled request acknowledges nothing.
/// `terminating`, `loggingOut` and `fenced` cancel the request in flight whatever it received and stop at the next
/// unit boundary (the next owner re-requests from the same `since` and re-applies idempotently, backbone 2.2).
///
/// A reference type shared by the runtime and the engine; its state is a mutex-guarded value.
///
/// ```swift
/// let stop = SyncStopSwitch()
/// let engine = SyncEngine(parts: parts, stop: stop)
/// stop.request(.requested)       // the app launched: yield
/// ```
package final class SyncStopSwitch: Sendable {
    /// The requested stop and the engine's waiters.
    private let state = Mutex(StopSwitchState())

    /// A switch with no stop requested.
    package init() {}

    /// Requests a stop; a stronger reason replaces a weaker one (`fenced` over `loggingOut` over `terminating` over
    /// `requested`), never the other way.
    package func request(_ reason: SyncStopReason) {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            switch state.stop {
            case .stopping(let current) where current.strength >= reason.strength:
                break
            case .stopping, .running:
                state.stop = .stopping(reason)
            }
            let waiting = Array(state.waiters.values)
            state.waiters = [:]
            return waiting
        }
        waiters.forEach { $0.resume() }
    }

    /// Whether a stop is requested, and why.
    package var current: SyncStopState {
        state.withLock { $0.stop }
    }

    /// Returns when a stop is requested (at once when one already is) or the calling task is cancelled.
    func waitForStop() async {
        let ticket = state.withLock { state -> Int in
            state.nextTicket += 1
            return state.nextTicket
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    if case .stopping = state.stop {
                        return true
                    }
                    if state.cancelled.remove(ticket) != nil {
                        return true
                    }
                    state.waiters[ticket] = continuation
                    return false
                }
                if resumeNow {
                    continuation.resume()
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
                guard let waiter = state.waiters.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return waiter
            }
            waiter?.resume()
        }
    }
}

/// Why an owner stops its sync engine (backbone 3.3 `YieldReason`).
package enum SyncStopReason: Sendable, Equatable {
    /// A higher-priority process asked: finish a flowing response, cancel a byte-less request.
    case requested
    /// The process is quitting: stop at the next unit boundary.
    case terminating
    /// The account is logging out: cancel the sync work at once.
    case loggingOut
    /// The writer was fenced: stop at once.
    case fenced

    /// The precedence of reasons.
    fileprivate var strength: Int {
        switch self {
        case .requested: 0
        case .terminating: 1
        case .loggingOut: 2
        case .fenced: 3
        }
    }

    /// Whether the reason lets a response that has received bytes finish.
    package var finishesFlowingResponse: Bool {
        switch self {
        case .requested: true
        case .terminating, .loggingOut, .fenced: false
        }
    }
}

/// Whether a stop is requested.
package enum SyncStopState: Sendable, Equatable {
    /// No stop.
    case running
    /// A stop for this reason.
    case stopping(SyncStopReason)
}

/// The switch's mutable state.
private struct StopSwitchState {
    /// The requested stop.
    var stop = SyncStopState.running
    /// Waiters by ticket.
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// Tickets whose task was cancelled before they waited.
    var cancelled: Set<Int> = []
    /// The last ticket handed out.
    var nextTicket = 0
}
