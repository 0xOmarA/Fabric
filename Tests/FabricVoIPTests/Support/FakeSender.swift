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

    /// The event types submitted, in order.
    var types: [String] {
        submissions.map(\.signal.eventType)
    }

    /// Records a submission.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        state.withLock { $0.submissions.append(Submission(signal: signal, reporter: reporter)) }
    }

    /// Records a cancellation.
    func cancelPending(_ call: CallKey) async {
        state.withLock { $0.cancelled.append(call) }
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
