import FabricCore
import FabricVoIP
import Synchronization

/// A signalling path that records every submission and cancellation; the test reports progress through each
/// submission's reporter.
final class FakeSender: CallSignalSender {
    /// The recorded state.
    private let state = Mutex(SenderState())

    /// Every submission in order.
    var submissions: [Submission] {
        state.withLock { $0.submissions }
    }

    /// Every cancelled call in order.
    var cancelled: [CallKey] {
        state.withLock { $0.cancelled }
    }

    /// For each cancellation in order, how many submissions came before it.
    var cancelledAfter: [Int] {
        state.withLock { $0.cancelledAfter }
    }

    /// Submissions (by event type) and cancellations (`cancel`) in the order they reached the path.
    var log: [String] {
        state.withLock { $0.log }
    }

    /// The event types submitted, in order.
    var types: [String] {
        submissions.map(\.signal.eventType)
    }

    /// Records a submission.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        state.withLock {
            $0.submissions.append(Submission(signal: signal, reporter: reporter))
            $0.log.append(signal.eventType)
        }
    }

    /// Records a cancellation.
    func cancelPending(_ call: CallKey) async {
        state.withLock { state in
            state.cancelled.append(call)
            state.cancelledAfter.append(state.submissions.count)
            state.log.append("cancel")
        }
    }

    /// The last submission of `type`; a missing one is a broken test.
    func last(_ type: String) -> Submission {
        guard let submission = submissions.last(where: { $0.signal.eventType == type }) else {
            preconditionFailure("no \(type) was submitted")
        }
        return submission
    }
}

/// One recorded submission.
struct Submission: Sendable {
    /// The signal.
    let signal: OutgoingCallSignal
    /// Where its progress goes.
    let reporter: CallSignalReporter
}

/// The fake's state.
private struct SenderState: Sendable {
    /// Submissions in order.
    var submissions: [Submission] = []
    /// Cancelled calls in order.
    var cancelled: [CallKey] = []
    /// The submission count at each cancellation.
    var cancelledAfter: [Int] = []
    /// Submissions and cancellations in order.
    var log: [String] = []
}

/// A fixed ICE server list.
struct FixedIceServers: IceServerSource {
    /// The servers.
    let servers: [IceServer]

    /// The servers.
    func iceServers() async -> [IceServer] {
        servers
    }
}
