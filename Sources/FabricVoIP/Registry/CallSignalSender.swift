package import FabricCore

/// How call signalling reaches the room: commands into DC's room-send intent kind on the call's own lane
/// (`LaneKey.call(room, call)`, backbone 4.3, 10.4), so invite, candidates and hangup stay ordered among
/// themselves and a parked text message at the head of the room's lane never holds a call event back.
///
/// Declared here, at the lowest level that consumes it (backbone G2); the runtime implements it over DC's send
/// kind (W7.1), whose encryption in E2EE rooms is EncryptionService's, as for any event. The implementation
/// reports progress through the reporter: `transmitAttempted` when the send's transmit request is first issued
/// (time spent before it, waiting for key shares or the once-per-boot identity gate, does not count towards
/// the 10 s signalling deadline, attack R1-IC-12), then `delivered` or `failed`. Later attempts may report
/// `transmitAttempted` again; the session keeps the first.
///
/// ```swift
/// try await sender.submit(signal, reporter: reporter)
/// await sender.cancelPending(signal.call)
/// ```
package protocol CallSignalSender: Sendable {
    /// Submits `signal` as a send command on `signal.call.lane` and reports its progress to `reporter`.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure)
    /// Cancels every signalling send of `call` that has not been delivered.
    func cancelPending(_ call: CallKey) async
}

/// The callback a sender reports one submission's progress through.
package struct CallSignalReporter: Sendable {
    /// Delivers one progress report to the session that submitted the signal.
    private let deliver: @Sendable (CallSignalProgress) async -> Void

    /// A reporter calling `deliver`.
    package init(_ deliver: @escaping @Sendable (CallSignalProgress) async -> Void) {
        self.deliver = deliver
    }

    /// Reports `progress`; returns once the session has applied it.
    package func report(_ progress: CallSignalProgress) async {
        await deliver(progress)
    }
}

/// How one signalling send progressed.
package enum CallSignalProgress: Sendable, Equatable {
    /// The transmit request was issued; the signalling deadline counts from the first such report.
    case transmitAttempted
    /// The homeserver accepted the event.
    case delivered(EventId)
    /// The send failed for good.
    case failed(CallSignalFailure)
}

/// Why a signalling send failed.
package enum CallSignalFailure: Error, Sendable, Equatable {
    /// The command could not be submitted (the inbox write failed).
    case notSubmitted
    /// The homeserver refused the event.
    case refused
    /// The homeserver never answered the send before the send queue gave up on it.
    case unanswered
    /// The send was cancelled.
    case cancelled
    /// The send is held until the user confirms the other person's changed identity (the trust policy), which the call
    /// cannot wait for.
    case identityUnconfirmed
}
