package import FabricCore

/// One account's typing announcements (ES 1.8.6 rule 11, `typing_notifications.md` 23 to 31): which rooms the user is
/// announced as typing in, and the stops that end them when the user pauses, starts composing in another room, leaves
/// the room's composer (a room switch, the window closing) or quits.
///
/// Composers decide their starts, refreshes and stops on send or clear (`TypingPolicy`) and deliver them here; the
/// ledger forwards each to `send`, the account's best-effort typing command on the independent lane. It also holds the
/// idle rule's one timer for the whole account: each committed keystroke moves its room's deadline
/// (`TypingPolicy.stopDeadline`), and the timer sleeps until the earliest deadline, so no keystroke starts or cancels
/// a timer of its own. When a deadline passes, the room's composer applies its policy's idle decision; a composer that
/// is gone is stopped by the ledger itself. A stop is sent at most once per announced start.
///
/// The timer sleeps on the account's injected clock (`TimeSource`) as a task of its activity, so tests advance a manual
/// clock past the pause and settle once the stop went out.
///
/// ```swift
/// let ledger = TypingLedger(time: time) { room, state in queue.yield(SetTypingCommand(room: room, typing: state)) }
/// ledger.deliver(.typing, in: room)
/// ledger.release(previous)      // a room switch
/// ledger.releaseAll()           // window close, quit
/// ```
package final class TypingLedger {
    /// Where the account's typing notifications go.
    private let send: @MainActor (RoomId, TypingState) -> Void
    /// The clocks the idle timer sleeps on.
    private let time: TimeSource
    /// The timer's task, while any announced room has a deadline.
    private let tasks = ModelTasks()
    /// The rooms announced as typing, with their composers and idle deadlines.
    private var rooms: [RoomId: TypingRoom] = [:]
    /// The order the rooms were announced in, so stops for several rooms go out in a fixed order.
    private var order: [RoomId] = []
    /// Whether the timer task runs.
    private var timing = false

    /// A ledger of an account whose typing notifications go to `send`, timing pauses on `time`.
    package init(time: TimeSource, send: @escaping @MainActor (RoomId, TypingState) -> Void) {
        self.time = time
        self.send = send
    }

    /// The rooms announced as typing now, in announcement order.
    package var announced: [RoomId] {
        order
    }

    /// A composer of `room` decided to send `state`. A start stops every other announced room first (the user started
    /// composing elsewhere), then goes out; a stop goes out once, and is dropped when the ledger already stopped the room.
    package func deliver(_ state: TypingState, in room: RoomId) {
        switch state {
        case .typing:
            for other in order where other != room {
                release(other)
            }
            if rooms[room] == nil {
                rooms[room] = TypingRoom(composer: nil, deadline: .none)
                order.append(room)
            }
            send(room, .typing)
        case .stopped:
            guard rooms.removeValue(forKey: room) != nil else {
                return
            }
            order.removeAll { $0 == room }
            send(room, .stopped)
        }
    }

    /// `composer` of `room` was typed in: the room's idle stop now falls due at `deadline`.
    package func typed(in room: RoomId, by composer: any TypingComposer, stopsAt deadline: TypingStopDeadline) {
        guard var entry = rooms[room] else {
            return
        }
        entry.composer = TypingComposerReference(composer)
        entry.deadline = deadline
        rooms[room] = entry
        startTimer()
    }

    /// The composer of `room` went away (another room shown, its thread closed): a start it announced is stopped now.
    package func release(_ room: RoomId) {
        guard let entry = rooms.removeValue(forKey: room) else {
            return
        }
        order.removeAll { $0 == room }
        entry.composer?.value?.typingReleased(at: time.continuousNow)
        send(room, .stopped)
    }

    /// Every composer of the account went away (the window closed, the app quits): one stop per announced room, none
    /// for a room never announced.
    package func releaseAll() {
        for room in order {
            release(room)
        }
    }

    /// Starts the timer task unless it runs.
    private func startTimer() {
        guard !timing else {
            return
        }
        timing = true
        let clock = OpenedClock.continuous(of: time)
        tasks.spawn(tracked: time.activity, "TypingLedger.idle") { [weak self] in
            while let wait = self?.nextWait() {
                do throws(CancellationError) {
                    try await clock.sleep(for: wait)
                } catch {
                    self?.timing = false
                    return
                }
                self?.stopIdleRooms()
            }
        }
    }

    /// How long until the earliest deadline (zero when one has passed), or nil when no announced room has one.
    private func nextWait() -> Duration? {
        let deadlines = rooms.values.compactMap { entry -> ContinuousClock.Instant? in
            guard case .at(let deadline) = entry.deadline else {
                return nil
            }
            return deadline
        }
        guard let earliest = deadlines.min() else {
            timing = false
            return nil
        }
        return max(.zero, earliest - time.continuousNow)
    }

    /// Stops every announced room whose deadline passed and whose composer agrees the user paused; a room whose
    /// composer is gone is stopped by the ledger.
    private func stopIdleRooms() {
        let now = time.continuousNow
        for room in order {
            guard let entry = rooms[room], case .at(let deadline) = entry.deadline, now >= deadline else {
                continue
            }
            guard let composer = entry.composer?.value else {
                release(room)
                continue
            }
            switch composer.typingIdle(at: now) {
            case .send(.stopped):
                deliver(.stopped, in: room)
            case .send(.typing), .wait:
                var waiting = entry
                waiting.deadline = composer.typingStopDeadline
                rooms[room] = waiting
            }
        }
    }
}

/// A composer whose typing the ledger times (ES 1.8.6 rule 11): it applies its policy's idle decision when the ledger's
/// timer reaches its deadline, and forgets its announcement when the ledger stops its room on its own.
package protocol TypingComposer: AnyObject {
    /// The policy's idle decision at `now`; a stop is recorded by the policy, and the ledger sends it.
    func typingIdle(at now: ContinuousClock.Instant) -> TypingDecision
    /// When the policy's idle stop falls due now.
    var typingStopDeadline: TypingStopDeadline { get }
    /// The ledger stopped the composer's room at `now` (another room was typed in, or the composer was released).
    func typingReleased(at now: ContinuousClock.Instant)
}

/// One announced room of the ledger.
private struct TypingRoom {
    /// The composer that last typed in it, held weakly.
    var composer: TypingComposerReference?
    /// When its idle stop falls due.
    var deadline: TypingStopDeadline
}

/// A weak reference to a composer, so the ledger never keeps a closed composer alive.
private struct TypingComposerReference {
    /// The composer, while it exists.
    weak var value: (any TypingComposer)?

    /// A reference to `composer`.
    init(_ composer: any TypingComposer) {
        value = composer
    }
}
