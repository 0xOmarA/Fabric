import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestHarness
import Foundation
import Synchronization

/// Everything one `RigHost` writes (PN 4.4: answers and events), held in memory instead of on standard output, with
/// event-driven waits: the line that answers a wait resumes it, and the end of the member (its run returned, or the rig
/// abandoned it) fails every wait with that end, as a `FabricHost` process's closed output fails its peer's waits.
///
/// A member that was abandoned writes nothing more: its later lines are dropped, as a dead process's are never read.
/// The events among them are kept apart (`droppedEvents(named:)`), so a test can show what the dead member still tried
/// to say, which no wait and no `events(named:)` ever sees.
///
/// ```swift
/// let lines = MemberLines(name: "app-1")
/// let output = HostOutput(sink: lines)
/// let owning = await lines.next(event: "ownership", from: 0)
/// ```
final class MemberLines: OutputSink {
    /// The member's name, for failures.
    let name: String
    /// The lines, waiters and the member's end.
    private let state = Mutex(LinesState())

    /// No lines yet, for the member called `name`.
    init(name: String) {
        self.name = name
    }

    /// Keeps `line`: an event goes to the waiters for its name, an answer is kept for its command. Dropped once the
    /// member ended by abandonment; a dropped event is kept apart, for `droppedEvents(named:)` only.
    func write(line: JSONValue) {
        guard let document = try? JSONDocument.parse(line.encoded()) else {
            return
        }
        let root = document.root
        let wakes: [EventWake] = state.withLock { state in
            let event = root[JSONKey("event")].flatMap { try? $0.string() }.flatMap { name in
                root[JSONKey("data")].map { PeerEvent(name: name, data: $0) }
            }
            guard state.end != .abandoned else {
                if let event {
                    state.dropped.append(event)
                }
                return []
            }
            if let event {
                let name = event.name
                let index = state.events.count
                state.events.append(event)
                let due = state.waiters.filter { $0.value.name == name && $0.value.from <= index }
                for ticket in due.keys {
                    state.waiters[ticket] = nil
                }
                return due.values.map { EventWake(resumer: $0.resumer, arrival: .arrived(event, index: index)) }
            }
            if let identifier = root[JSONKey("id")].flatMap({ try? $0.int64() }) {
                state.answers[identifier] = document
            }
            return []
        }
        for wake in wakes {
            _ = wake.resumer.resume(returning: wake.arrival)
        }
    }

    /// A command id no line used before.
    func nextIdentifier() -> Int64 {
        state.withLock { state in
            state.lastIdentifier += 1
            return state.lastIdentifier
        }
    }

    /// The answer line of command `identifier`, absent when none was written.
    func answer(to identifier: Int64) -> JSONDocument? {
        state.withLock { $0.answers[identifier] }
    }

    /// Every event named `name` so far, oldest first.
    func events(named name: String) -> [PeerEvent] {
        state.withLock { state in state.events.filter { $0.name == name } }
    }

    /// Every event named `name` the member wrote after it was abandoned, oldest first: dropped, as a dead process's
    /// output is never read, and kept only so a test can show the dead member never claimed what it must not.
    func droppedEvents(named name: String) -> [PeerEvent] {
        state.withLock { state in state.dropped.filter { $0.name == name } }
    }

    /// The first event named `name` at or after position `from` of every event the member wrote, waiting for it: it
    /// resumes on its arrival, on the member's end or on the cancellation of the calling task.
    func next(event name: String, from position: Int) async -> LineArrival {
        let ticket = state.withLock { state -> Int in
            state.lastTicket += 1
            return state.lastTicket
        }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<LineArrival, Never>) in
                let ready = state.withLock { state -> LineArrival? in
                    if let index = state.events.indices.first(where: { $0 >= position && state.events[$0].name == name }) {
                        return .arrived(state.events[index], index: index)
                    }
                    if let end = state.end {
                        return .ended(end)
                    }
                    if Task.isCancelled {
                        return .cancelled
                    }
                    state.waiters[ticket] = EventWaiter(name: name, from: position, resumer: resumer)
                    return nil
                }
                if let ready {
                    _ = resumer.resume(returning: ready)
                }
            }
        } onCancel: {
            let waiter = state.withLock { $0.waiters.removeValue(forKey: ticket) }
            _ = waiter?.resumer.resume(returning: .cancelled)
        }
    }

    /// Records the member's end and fails every wait with it; the first end recorded stays.
    func end(_ end: MemberEnd) {
        let waiters = state.withLock { state -> [EventWaiter] in
            if state.end == nil {
                state.end = end
            }
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters {
            _ = waiter.resumer.resume(returning: .ended(end))
        }
    }

    /// How the member ended, absent while it runs.
    var ending: MemberEnd? {
        state.withLock { $0.end }
    }
}

/// How a rig member ended.
enum MemberEnd: Sendable, Equatable {
    /// Its run returned after a quit: every lease ended.
    case quit
    /// Its agent's stop bound passed before every lease had ended.
    case bounded
    /// The rig abandoned it: it stands for a process that is gone.
    case abandoned

    /// The end of a run that returned `ending`.
    init(_ ending: HostEnding) {
        switch ending {
        case .quit: self = .quit
        case .bounded: self = .bounded
        }
    }
}

/// What a wait for a member's event found.
enum LineArrival: Sendable {
    /// The event, at this position of every event the member wrote.
    case arrived(PeerEvent, index: Int)
    /// The member ended first.
    case ended(MemberEnd)
    /// The waiting task was cancelled.
    case cancelled
}

/// A wait for an event.
private struct EventWaiter: Sendable {
    /// The event name.
    let name: String
    /// The first position that counts.
    let from: Int
    /// Resumes the waiting task.
    let resumer: TrackedResumer<LineArrival, Never>
}

/// A waiter to resume, collected under the lock and resumed after it.
private struct EventWake {
    /// The waiter's resumer.
    let resumer: TrackedResumer<LineArrival, Never>
    /// What it is resumed with.
    let arrival: LineArrival
}

/// What a `MemberLines` holds.
private struct LinesState {
    /// Every event, in order.
    var events: [PeerEvent] = []
    /// Every event written after the member was abandoned, in order; no wait sees them.
    var dropped: [PeerEvent] = []
    /// Answer lines by command id.
    var answers: [Int64: JSONDocument] = [:]
    /// The last command id handed out.
    var lastIdentifier: Int64 = 0
    /// The last waiter ticket handed out.
    var lastTicket = 0
    /// The waits for events, by ticket.
    var waiters: [Int: EventWaiter] = [:]
    /// How the member ended, absent while it runs.
    var end: MemberEnd?
}
