import FabricCore
import FabricJSON
import FabricVoIP
import Synchronization

/// Fabric's signalling path in the call tests: each `m.call.*` event the session machine submits is recorded
/// and delivered to the aiortc call peer's `deliver` command, as a homeserver would deliver it to the other
/// member of the room.
///
/// Progress is reported like the room-send path does: `transmitAttempted` when the delivery starts and
/// `delivered` when the peer took the event. While the gate is held, submissions queue (and count as
/// submitted, which is what makes Fabric's own invite "out" for the glare rule); `release()` delivers the queue
/// in order and opens the gate.
final class PipeSignalSender: CallSignalSender {
    /// The peer the events go to.
    private let peer: CallPeerProcess
    /// The sending user, as the peer sees it.
    private let ownUser: String
    /// Recorded events, the gate and the queue.
    private let state = Mutex(SenderState())

    /// A sender delivering to `peer` as `ownUser`.
    init(peer: CallPeerProcess, ownUser: String) {
        self.peer = peer
        self.ownUser = ownUser
    }

    /// Every event submitted so far, in order.
    var sent: [SentSignal] {
        state.withLock { $0.sent }
    }

    /// The event types submitted so far, in order.
    var types: [String] {
        sent.map(\.type)
    }

    /// Queues later submissions instead of delivering them.
    func hold() {
        state.withLock { $0.gate = .held }
    }

    /// Delivers the queued submissions in order, then delivers new ones at once.
    func release() async throws {
        while let next = state.withLock({ state -> QueuedSignal? in
            guard !state.queue.isEmpty else {
                state.gate = .open
                return nil
            }
            return state.queue.removeFirst()
        }) {
            try await deliver(next)
        }
    }

    /// Records `signal` and delivers it, or queues it while the gate is held.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        let draft = signal.revealForSending()
        let queued = QueuedSignal(
            room: signal.call.room.rawValue, signal: SentSignal(type: draft.type, content: draft.content, at: .now),
            reporter: reporter)
        let gate = state.withLock { state -> SenderGate in
            state.sent.append(queued.signal)
            if case .held = state.gate {
                state.queue.append(queued)
            }
            return state.gate
        }
        guard case .open = gate else {
            return
        }
        do {
            try await deliver(queued)
        } catch {
            throw .refused
        }
    }

    /// Nothing is pending outside the queue, which a cancelled call drops.
    func cancelPending(_ call: CallKey) async {
        state.withLock { state in state.queue.removeAll { $0.room == call.room.rawValue } }
    }

    /// Delivers one event to the peer and reports its progress.
    private func deliver(_ queued: QueuedSignal) async throws {
        await queued.reporter.report(.transmitAttempted)
        _ = try await peer.send(
            "deliver",
            [
                "room": .string(queued.room), "sender": .string(ownUser), "type": .string(queued.signal.type),
                "content": queued.signal.content,
            ])
        let number = state.withLock { state in
            defer { state.delivered += 1 }
            return state.delivered
        }
        guard let event = try? EventId("$fabric\(number):fabric.test") else {
            throw RigFailure.malformed("event id")
        }
        await queued.reporter.report(.delivered(event))
    }
}

/// One event Fabric submitted.
struct SentSignal: Sendable {
    /// The event type.
    let type: String
    /// The content.
    let content: JSONValue
    /// When it was submitted.
    let at: ContinuousClock.Instant
}

/// A submission waiting behind the gate.
private struct QueuedSignal: Sendable {
    /// The room.
    let room: String
    /// The event.
    let signal: SentSignal
    /// Where its progress goes.
    let reporter: CallSignalReporter
}

/// Whether submissions are delivered at once.
private enum SenderGate: Sendable {
    /// Delivered at once.
    case open
    /// Queued until `release()`.
    case held
}

/// The sender's state.
private struct SenderState: Sendable {
    /// Every submission.
    var sent: [SentSignal] = []
    /// The gate.
    var gate = SenderGate.open
    /// Submissions behind the gate.
    var queue: [QueuedSignal] = []
    /// Events delivered so far.
    var delivered = 0
}
