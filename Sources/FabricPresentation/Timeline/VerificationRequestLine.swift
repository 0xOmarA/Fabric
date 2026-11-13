package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// What a conversation says about an in-room verification (DESIGN.md 3.14.7, C46): one system line at the request's
/// place, which tells who asked whom and how the verification ended; the flow's other events (`ready`, `start`,
/// `accept`, `key`, `mac`, `done`, `cancel`) are steps of the same flow and show nothing of their own.
///
/// The outcome is EI's: the flow this Mac stored for the request (`VerificationFlowReader.flow`, keyed by the request's
/// event ID), read in the timeline's snapshot, so the line follows the flow as it moves.
nonisolated package struct VerificationRequestLine: Sendable, Hashable {
    /// Who asked.
    package let direction: VerificationDirection
    /// The other person: the requester of an incoming request, the person asked by the account's own.
    package let peer: UserText
    /// How far the flow came, as this Mac knows it.
    package let outcome: VerificationLineOutcome

    /// A line of these parts.
    package init(direction: VerificationDirection, peer: UserText, outcome: VerificationLineOutcome) {
        self.direction = direction
        self.peer = peer
        self.outcome = outcome
    }
}

/// Who sent a verification request.
nonisolated package enum VerificationDirection: Sendable, Hashable {
    /// The other person asked the account.
    case incoming
    /// The account asked the other person (from this Mac or another of its devices).
    case outgoing
}

/// How a verification came out, in the words a person needs (3.14.7's table).
nonisolated package enum VerificationLineOutcome: Sendable, Hashable {
    /// Still open: requested, or being compared.
    case open
    /// The account verified the other person.
    case verified
    /// The other person cancelled it.
    case cancelledByThem
    /// The user cancelled or ignored it on this Mac.
    case cancelledByYou
    /// It lapsed without an answer.
    case expired
    /// Another of the user's devices answered it.
    case answeredElsewhere
    /// It ended without trust: the codes differed, a key did not match, or a signature could not be made.
    case failed
    /// This Mac holds no flow for it (sent or answered before this Mac joined, or another device's alone).
    case notOnThisMac
}

/// Reads a request's line from EI's flow store.
nonisolated package enum VerificationRequestLines {
    /// Who asked whom and how the flow of the request `event` sent by `sender` to `to` (its `to`, or nil when the
    /// content names nobody) came out, the account being `own`: the room names the peer afterwards.
    static func read(of event: EventId, sender: UserId, to: UserId?, own: OwnDevice, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> (direction: VerificationDirection, peer: UserId, outcome: VerificationLineOutcome)
    {
        let direction: VerificationDirection = sender == own.user ? .outgoing : .incoming
        let flow = try VerificationFlowReader(device: own).flow(FlowID(event: event), in: snapshot)
        let peer = direction == .incoming ? sender : flow?.peerUser ?? to ?? sender
        return (direction, peer, flow.map { outcome(of: $0.phase) } ?? .notOnThisMac)
    }

    /// The outcome a flow's phase says.
    static func outcome(of phase: VerificationPhase) -> VerificationLineOutcome {
        guard case .done(let result) = phase else {
            return .open
        }
        switch result {
        case .verified, .verifiedWithoutSecrets:
            return .verified
        case .cancelled(by: .peer, code: .accepted):
            return .answeredElsewhere
        case .cancelled(by: .peer, code: .timeout), .timedOut:
            return .expired
        case .cancelled(by: .peer, _):
            return .cancelledByThem
        case .cancelled(by: .local(.user), _):
            return .cancelledByYou
        case .cancelled(by: .local, _), .failed:
            return .failed
        }
    }

    /// The `to` of an in-room request's content (`m.key.verification.request`), when `content` is one; nil for any
    /// other content and for one that does not parse.
    static func requestTarget(of content: [UInt8]) -> RequestContent {
        guard let document = try? JSONDocument.parse(content), (try? document.root.decode(String.self, at: "msgtype")) == "m.key.verification.request"
        else {
            return .notARequest
        }
        return .request(to: try? document.root.decode(UserId.self, at: "to"))
    }

    /// Whether content is an in-room verification request, and whom it asks.
    enum RequestContent: Equatable {
        /// Any other content.
        case notARequest
        /// A request, to this user when it names one.
        case request(to: UserId?)

        /// What a clear content's `msgtype` and `to`, read by the store, say.
        init(msgtype: String?, to: String?) {
            self = msgtype == "m.key.verification.request" ? .request(to: to.flatMap { try? UserId($0) }) : .notARequest
        }
    }
}
