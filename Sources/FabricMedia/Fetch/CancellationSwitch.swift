internal import FabricCore
internal import Synchronization

/// A one-way switch that ends `wait()` for every waiter once tripped: how the media repository cancels one
/// running fetch among the many children of its task group (a child task cannot be cancelled on its own, and
/// no package may start a task of its own, BB 6.4). A waiter parks as a tracked wait whose waker is the tracked task
/// that trips the switch or the waiter's own cancellation (backbone 3.7).
///
/// ```swift
/// group.addTask { await fetch() }
/// group.addTask { await cancellation.wait() }   // returns once tripped; the group then cancels the fetch
/// ```
final class CancellationSwitch: Sendable {
    /// Waiters, or tripped.
    private let state = Mutex(SwitchState())

    /// An armed switch.
    init() {}

    /// Trips the switch and wakes every waiter; later waits return at once.
    func trip() {
        let waiters = state.withLock { state -> [TrackedResumer<Void, Never>] in
            state.tripped = .tripped
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0.resume(returning: ()) }
    }

    /// Whether the switch was tripped.
    var position: SwitchPosition {
        state.withLock { $0.tripped }
    }

    /// Returns once the switch is tripped or the waiting task is cancelled.
    func wait() async {
        let ticket = state.withLock { state -> UInt64 in
            state.nextTicket &+= 1
            return state.nextTicket
        }
        await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
                let resumeNow = state.withLock { state -> Bool in
                    guard state.tripped == .armed, !state.cancelled.contains(ticket) else {
                        state.cancelled.remove(ticket)
                        return true
                    }
                    state.waiters[ticket] = resumer
                    return false
                }
                if resumeNow {
                    resumer.resume(returning: ())
                }
            }
        } onCancel: {
            let waiter = state.withLock { state -> TrackedResumer<Void, Never>? in
                guard let waiter = state.waiters.removeValue(forKey: ticket) else {
                    state.cancelled.insert(ticket)
                    return nil
                }
                return waiter
            }
            waiter?.resume(returning: ())
        }
    }
}

/// Whether a switch was tripped.
enum SwitchPosition: Equatable {
    /// Not yet.
    case armed
    /// Tripped.
    case tripped
}

/// The state of a switch.
private struct SwitchState {
    /// The position.
    var tripped = SwitchPosition.armed
    /// The last ticket handed out.
    var nextTicket: UInt64 = 0
    /// Parked waiters.
    var waiters: [UInt64: TrackedResumer<Void, Never>] = [:]
    /// Tickets whose task was cancelled before they parked.
    var cancelled: Set<UInt64> = []
}
