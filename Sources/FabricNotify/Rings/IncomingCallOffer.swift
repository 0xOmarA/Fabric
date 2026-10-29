package import FabricStore

/// Whether the account may answer or decline a call that rings for it (ES 1.4.7's Calls row, CR-W12-74).
///
/// A ring's notification carries Answer and Decline, and each sends an `m.call.*` event (`m.call.answer`,
/// `m.call.reject` or `m.call.hangup`). Those are not `m.room.message`, which `guest_access.md` lets a guest send only
/// from v1.2, so the ledger asks this before it rings: an account not offered calls gets the invite as a "Call from"
/// notification without Answer and Decline instead (PN 1.9). The runtime answers from the account's access and the
/// stored server facts (`AccessProfile.incomingCalls`), so the agent and the app ring alike.
///
/// ```swift
/// guard try configuration.incomingCalls.availability(in: txn) == .answerable else { return presentCallFrom() }
/// ```
package protocol IncomingCallOffer: Sendable {
    /// Whether the account may answer and decline calls, as `txn` holds its facts now.
    func availability(in txn: borrowing WriteTransaction) throws(StoreFailure) -> IncomingCallAvailability
}

/// Whether a call that rings for the account can be answered and declined from its ring.
package enum IncomingCallAvailability: Sendable, Equatable {
    /// The account may send the call's answer and rejection: the ring is presented with Answer and Decline.
    case answerable
    /// The account is not offered calls (a guest on a server not known to advertise v1.2): nothing a ring offers could
    /// be sent, so the invite is presented as a "Call from" notification with no ring.
    case notOffered
}

/// A full account's calls: every ring can be answered and declined, whatever the server advertises.
package struct AnswerableCalls: IncomingCallOffer {
    /// The offer.
    package init() {}

    /// Always `answerable`.
    package func availability(in txn: borrowing WriteTransaction) throws(StoreFailure) -> IncomingCallAvailability {
        .answerable
    }
}
