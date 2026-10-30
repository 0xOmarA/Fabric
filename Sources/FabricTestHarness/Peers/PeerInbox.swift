internal import FabricJSON
internal import Foundation
internal import Synchronization

/// What a `JSONLinePeer` has received from its counterpart, and the callers waiting for more.
///
/// The process's output watcher hands every line to `receive(_:)` as it arrives (inside the line buffer's lock, so
/// in order) and calls `end()` when the output ends. Waiters register under the lock and are resumed by the line
/// that answers them, by the end of the output, or by the cancellation of their task, whichever comes first.
final class PeerInbox: Sendable {
    /// The guarded state.
    private let state = Mutex(State())

    /// An empty inbox.
    init() {}

    /// The id for the next command.
    func nextIdentifier() -> Int {
        state.withLock { state in
            defer { state.nextIdentifier += 1 }
            return state.nextIdentifier
        }
    }

    /// Every event received so far, in arrival order.
    var events: [PeerEvent] {
        state.withLock { $0.events }
    }

    /// Parses one output line: an answer goes to its waiter (or is kept for one), an event is appended and handed
    /// to the waiters for its name. Lines that are neither are ignored (a counterpart may print other things).
    func receive(_ line: String) {
        guard let document = try? JSONDocument.parse(Array(line.utf8)) else {
            return
        }
        receive(document: document)
    }

    /// Takes one parsed output line, as `receive(_:)` does; a `PeerHost` parses each line once to find the peer it
    /// names and hands the document to that peer's inbox.
    func receive(document: JSONDocument) {
        let root = document.root
        if let event = root[JSONKey("event")], let name = try? event.string(), let data = root[JSONKey("data")] {
            deliver(PeerEvent(name: name, data: data))
        } else if let identifier = root[JSONKey("id")].flatMap({ try? $0.int64() }) {
            deliver(JSONLinePeer.Answer(document: document), to: Int(identifier))
        }
    }

    /// Marks the output as ended and fails every waiter with `ended`.
    func end() {
        let waiting = state.withLock { state -> Waiting in
            state.end = .ended
            defer {
                state.answerWaiters = [:]
                state.eventWaiters = [:]
            }
            return Waiting(answers: Array(state.answerWaiters.values), events: state.eventWaiters.values.map(\.continuation))
        }
        for waiter in waiting.answers {
            waiter.resume(returning: .ended)
        }
        for waiter in waiting.events {
            waiter.resume(returning: .ended)
        }
    }

    /// The answer to command `identifier`, waiting for it while the output is open.
    func answer(to identifier: Int) async -> AnswerWait {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AnswerWait, Never>) in
                let ready = state.withLock { state -> AnswerWait? in
                    if let answer = state.answers.removeValue(forKey: identifier) {
                        return .arrived(answer)
                    }
                    guard state.end == .open else {
                        return .ended
                    }
                    guard !Task.isCancelled else {
                        return .cancelled
                    }
                    state.answerWaiters[identifier] = continuation
                    return nil
                }
                if let ready {
                    continuation.resume(returning: ready)
                }
            }
        } onCancel: {
            state.withLock { $0.answerWaiters.removeValue(forKey: identifier) }?.resume(returning: .cancelled)
        }
    }

    /// The first event named `name` at or after position `index` of the event list, waiting for one while the
    /// output is open.
    func event(named name: String, from index: Int) async -> EventWait {
        let ticket = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<EventWait, Never>) in
                let ready = state.withLock { state -> EventWait? in
                    if let found = state.events.indices.dropFirst(index).first(where: { state.events[$0].name == name }) {
                        return .arrived(state.events[found], index: found)
                    }
                    guard state.end == .open else {
                        return .ended
                    }
                    guard !Task.isCancelled else {
                        return .cancelled
                    }
                    state.eventWaiters[ticket] = EventWaiter(name: name, continuation: continuation)
                    return nil
                }
                if let ready {
                    continuation.resume(returning: ready)
                }
            }
        } onCancel: {
            state.withLock { $0.eventWaiters.removeValue(forKey: ticket) }?.continuation.resume(returning: .cancelled)
        }
    }

    /// Hands `answer` to the waiter for `identifier`, or keeps it until one asks.
    private func deliver(_ answer: JSONLinePeer.Answer, to identifier: Int) {
        let waiter = state.withLock { state -> CheckedContinuation<AnswerWait, Never>? in
            guard let waiter = state.answerWaiters.removeValue(forKey: identifier) else {
                state.answers[identifier] = answer
                return nil
            }
            return waiter
        }
        waiter?.resume(returning: .arrived(answer))
    }

    /// Appends `event` and resumes every waiter for its name.
    private func deliver(_ event: PeerEvent) {
        let delivery = state.withLock { state -> EventDelivery in
            state.events.append(event)
            let matching = state.eventWaiters.filter { $0.value.name == event.name }
            for ticket in matching.keys {
                state.eventWaiters[ticket] = nil
            }
            return EventDelivery(index: state.events.count - 1, waiters: matching.values.map(\.continuation))
        }
        for waiter in delivery.waiters {
            waiter.resume(returning: .arrived(event, index: delivery.index))
        }
    }

    /// An appended event's position and the waiters to resume outside the lock.
    private struct EventDelivery {
        /// The event's position in the event list.
        let index: Int
        /// Callers waiting for its name.
        let waiters: [CheckedContinuation<EventWait, Never>]
    }

    /// Whether the counterpart's output is still open.
    private enum OutputEnd: Equatable {
        /// Lines may still arrive.
        case open
        /// The output ended; nothing more will arrive.
        case ended
    }

    /// One caller waiting for an event.
    private struct EventWaiter {
        /// The event name it waits for.
        let name: String
        /// The suspended caller.
        let continuation: CheckedContinuation<EventWait, Never>
    }

    /// The waiters `end()` resumes outside the lock.
    private struct Waiting {
        /// Callers waiting for answers.
        let answers: [CheckedContinuation<AnswerWait, Never>]
        /// Callers waiting for events.
        let events: [CheckedContinuation<EventWait, Never>]
    }

    /// The guarded state.
    private struct State {
        /// The next command id.
        var nextIdentifier = 1
        /// Answers that arrived before anyone asked for them, by command id.
        var answers: [Int: JSONLinePeer.Answer] = [:]
        /// Callers waiting for an answer, by command id.
        var answerWaiters: [Int: CheckedContinuation<AnswerWait, Never>] = [:]
        /// Events in arrival order.
        var events: [PeerEvent] = []
        /// Callers waiting for an event, by ticket.
        var eventWaiters: [UUID: EventWaiter] = [:]
        /// Whether the output is still open.
        var end = OutputEnd.open
    }
}

/// How a wait for an answer ended.
enum AnswerWait: Sendable {
    /// The answer line arrived.
    case arrived(JSONLinePeer.Answer)
    /// The output ended without it.
    case ended
    /// The waiting task was cancelled.
    case cancelled
}

/// How a wait for an event ended.
enum EventWait: Sendable {
    /// An event of the name arrived; `index` is its position in the event list.
    case arrived(PeerEvent, index: Int)
    /// The output ended without one.
    case ended
    /// The waiting task was cancelled.
    case cancelled
}
