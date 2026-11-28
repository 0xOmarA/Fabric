package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork

/// Why a guest's join failed, as ES 1.4.7 words it (DC 9.10). The code alone cannot say why: tuwunel answers
/// `M_FORBIDDEN` both for a room that does not allow guests and for a room its server is not yet in (EI T6), so the
/// reason follows the code and what the account knows of the room when the failure is shown. DC decides it, so the
/// window (FabricUI's `GuestCopy`) and a notification's `responseNotSent` alert (PN 1.3.7) word it alike.
///
/// ```swift
/// let reason = GuestJoinFailure.classify(failure, guestAccess: .canJoin, joinRule: .letsTheGuestIn, server: server)
/// let stored = GuestJoinFailure.classify(stored: .rejected(code), knowledge: knowledge, server: server)
/// ```
nonisolated package enum GuestJoinFailure: Sendable, Equatable {
    /// "This room doesn't allow guests." An invite stays listed with Decline.
    case roomDoesNotAllowGuests
    /// "<server> can't reach this room from a guest account."
    case unreachableFromGuest(ServerName)
    /// The sentence a member gets for that refusal (invitation only, a ban).
    case memberRefusal(MemberJoinRefusal)
    /// Not a refusal ES 1.4.7 words for guests: the failure keeps a member's wording.
    case notGuestSpecific

    /// The reason of `failure` for a guest's join of a room whose guest access and join rule are as the account knows
    /// them when the failure is shown (stored state, a preview, a summary, the directory's `guest_can_join`, an invite's
    /// stripped state), on the guest's `server`.
    package static func classify(
        _ failure: NetworkFailure, guestAccess: KnownGuestAccess, joinRule: KnownJoinRule, server: ServerName
    ) -> GuestJoinFailure {
        switch failure {
        case .rejected(_, status: 403):
            return forbidden(guestAccess: guestAccess, joinRule: joinRule, server: server)
        case .rejected(_, status: 404), .rejected(.unknown, _), .serverUnavailable(status: 502):
            return .unreachableFromGuest(server)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
            .protocolViolation, .cancelled, .localFault:
            return .notGuestSpecific
        }
    }

    /// The reason of a join intent that ended `reason` (the intent keeps the server's code, not its status), for a room
    /// the account knows as `knowledge`: `M_FORBIDDEN` (and `M_GUEST_ACCESS_FORBIDDEN`) stand for the 403 rows of
    /// ES 1.4.7's table, `M_NOT_FOUND` and `M_UNKNOWN` for the rows whose server had no one to ask; every other end
    /// keeps a member's wording.
    package static func classify(stored reason: TerminalReason, knowledge: GuestJoinKnowledge, server: ServerName) -> GuestJoinFailure {
        guard case .rejected(let code) = reason else {
            return .notGuestSpecific
        }
        switch code.rawValue {
        case "M_FORBIDDEN", "M_GUEST_ACCESS_FORBIDDEN":
            return forbidden(guestAccess: knowledge.guestAccess, joinRule: knowledge.joinRule, server: server)
        case "M_NOT_FOUND", "M_UNKNOWN":
            return .unreachableFromGuest(server)
        default:
            return .notGuestSpecific
        }
    }

    /// The 403 rows of ES 1.4.7's table.
    private static func forbidden(guestAccess: KnownGuestAccess, joinRule: KnownJoinRule, server: ServerName) -> GuestJoinFailure {
        switch (guestAccess, joinRule) {
        case (.otherOrUnknown, _): .roomDoesNotAllowGuests
        case (.canJoin, .letsTheGuestIn): .unreachableFromGuest(server)
        case (.canJoin, .refuses(let refusal)): .memberRefusal(refusal)
        }
    }
}

/// A room's guest access as the account knows it (DC 9.10).
nonisolated package enum KnownGuestAccess: Sendable, Equatable {
    /// `can_join`.
    case canJoin
    /// `forbidden` or another value, known state without the event, or unknown (an invite's stripped state rarely
    /// carries it).
    case otherOrUnknown

    /// What a source outside the store adds (a preview's or the directory's `guest_can_join`): either one saying
    /// `can_join` is enough, since only a room that allows guests says so.
    package func merging(_ other: KnownGuestAccess) -> KnownGuestAccess {
        switch (self, other) {
        case (.canJoin, _), (_, .canJoin): .canJoin
        case (.otherOrUnknown, .otherOrUnknown): .otherOrUnknown
        }
    }
}

/// What a room's known join rule says of a guest's join.
nonisolated package enum KnownJoinRule: Sendable, Equatable {
    /// Public, or the guest holds an invite (or the rule is not known): nothing in the rule explains a refusal.
    case letsTheGuestIn
    /// The rule explains the refusal.
    case refuses(MemberJoinRefusal)
}

/// A refusal a member's join also meets.
nonisolated package enum MemberJoinRefusal: Sendable, Equatable {
    /// Invitation only, without an invite.
    case invitationOnly
    /// The user is banned.
    case banned
}

/// What the store knows of a room a guest tried to join (DC 9.10): its guest access from the room's state or an
/// invite's stripped state, and whether its join rule or the account's own membership explains a refusal.
///
/// ```swift
/// let knowledge = try GuestJoinKnowledge.read(room, account: me, in: snapshot)
/// ```
nonisolated package struct GuestJoinKnowledge: Sendable, Equatable {
    /// The room's guest access.
    package let guestAccess: KnownGuestAccess
    /// What its join rule says.
    package let joinRule: KnownJoinRule

    /// Knowledge from its parts.
    package init(guestAccess: KnownGuestAccess, joinRule: KnownJoinRule) {
        self.guestAccess = guestAccess
        self.joinRule = joinRule
    }

    /// The knowledge with a guest access another source reported merged in.
    package func merging(_ access: KnownGuestAccess) -> GuestJoinKnowledge {
        GuestJoinKnowledge(guestAccess: guestAccess.merging(access), joinRule: joinRule)
    }

    /// What the store holds of `room` for the account of `account`: an invite lets the guest in and a ban refuses it;
    /// otherwise the join rule from the room's state or the invite's stripped state decides (public lets in, every
    /// rule that needs an invite refuses, an unknown rule explains nothing).
    package static func read<Store: RoomStateQuerying & ~Copyable>(
        _ room: RoomId, account: UserId, in store: borrowing Store
    ) throws(StoreFailure) -> GuestJoinKnowledge {
        let facts = RoomFacts(account: account)
        var guestAccess = KnownGuestAccess.otherOrUnknown
        if case .known(.canJoin) = try RoomGuestAccess.read(of: room, in: store) {
            guestAccess = .canJoin
        }
        let stripped = try strippedState(of: room, in: store)
        if let content = stripped?.content(type: "m.room.guest_access"), let parsed = try? GuestAccessContent(json: content),
            parsed.guestAccess == .canJoin
        {
            guestAccess = .canJoin
        }
        let joinRule: KnownJoinRule
        switch try facts.ownMembership(of: room, in: store) {
        case .known(.invited):
            joinRule = .letsTheGuestIn
        case .known(.banned):
            joinRule = .refuses(.banned)
        case .known(.joined), .known(.knocked), .known(.left), .known(.outsider), .confirmedAbsent, .unknown, .unavailable:
            joinRule = try rule(of: room, stripped: stripped, facts: facts, in: store)
        }
        return GuestJoinKnowledge(guestAccess: guestAccess, joinRule: joinRule)
    }

    /// The join rule's verdict from the room's state, else from an invite's stripped state.
    private static func rule<Store: RoomStateQuerying & ~Copyable>(
        of room: RoomId, stripped: StrippedState?, facts: RoomFacts, in store: borrowing Store
    ) throws(StoreFailure) -> KnownJoinRule {
        var content: JSONView?
        if case .content(let view) = try facts.state("m.room.join_rules", of: room, in: store) {
            content = view
        } else {
            content = stripped?.content(type: "m.room.join_rules")
        }
        guard let content, let rules = try? JoinRulesContent(json: content) else {
            return .letsTheGuestIn
        }
        switch rules.joinRule {
        case .public, .unknown: return .letsTheGuestIn
        case .invite, .private, .knock, .restricted, .knockRestricted: return .refuses(.invitationOnly)
        }
    }

    /// The stripped state of the room's invite or knock, when the store holds one.
    private static func strippedState<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> StrippedState?
    {
        guard case .interned(let nid) = try store.lookup(room), let invite = try store.query(InviteRowQuery.byRoom, nid).first else {
            return nil
        }
        return StrippedState(bytes: invite.stripped)
    }
}

/// The newest join of a room that failed for good and still waits in the room's lane (backbone 4.4: a failed head
/// stays until the user retries or cancels it, C54), read for the surfaces that word it (ES 1.4.7, DC 9.10).
///
/// ```swift
/// if case .failed(let join) = try FailedJoins.newest(in: room, in: snapshot) { show(join.reason) }
/// ```
nonisolated package enum FailedJoins {
    /// The newest failed `sync.membership` join on `room`'s lane, or none.
    package static func newest(in room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailedJoinLookup {
        let lane = LaneKey.room(room).encoded
        for bytes in try snapshot.query(FailedMembershipQuery.onLane, lane) {
            guard let id = try? IntentID(bytes: bytes), case .found(let header) = try IntentRecords.header(of: id, in: snapshot),
                case .known(let reason) = header.terminalReason,
                case .found(let payload) = try IntentRecords.payload(of: id, as: MembershipKind.self, in: snapshot),
                case .join = payload.action
            else {
                continue
            }
            return .failed(FailedJoin(intent: id, reason: reason, limit: header.refusalLimit))
        }
        return .none
    }
}

/// What `FailedJoins.newest` found.
nonisolated package enum FailedJoinLookup: Sendable, Equatable {
    /// No failed join waits in the room's lane.
    case none
    /// This one.
    case failed(FailedJoin)
}

/// A join that failed for good.
nonisolated package struct FailedJoin: Sendable, Equatable {
    /// Its intent, which a decline or a retry settles.
    package let intent: IntentID
    /// Why it failed.
    package let reason: TerminalReason
    /// The account limit the server refused it for, when the intent kept one (C-303).
    package let limit: RefusalLimit?

    /// A failed join from its parts.
    package init(intent: IntentID, reason: TerminalReason, limit: RefusalLimit? = nil) {
        self.intent = intent
        self.reason = reason
        self.limit = limit
    }
}

/// The failed membership intents of one serial lane.
nonisolated enum FailedMembershipQuery: StoreQuery {
    /// By the lane's stored key, newest first.
    case onLane

    /// The lane's key text.
    typealias Bindings = String
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL; state 5 is `failed`, served by `intent_runnable` (state, lane, lane_seq).
    var sql: StaticString {
        "SELECT intent_id FROM intent WHERE state = 5 AND lane = ?1 AND kind = 'sync.membership' ORDER BY lane_seq DESC"
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
