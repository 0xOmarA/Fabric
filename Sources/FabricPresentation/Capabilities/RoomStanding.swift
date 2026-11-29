package import FabricAPI
package import FabricCore
internal import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricWork
internal import Observation

/// Where the account stands in one room, for the bar that takes the composer's place when sending is not possible
/// (DESIGN C14, [C60], ES 1.4.7): joined (the composer), invited (Accept and Decline, with the last Accept's refusal),
/// a request to join someone refused ("Your request to join wasn't accepted", with Ask Again while the knock conditions
/// hold), a pending request, or a departure with the actions permitted by the room and the account.
///
/// A guest's refused Accept keeps the invite listed with Decline (DC 9.10): the reading names the refusal from the
/// failed join still waiting in the room's lane, worded from the code and what the account knows of the room.
///
/// ```swift
/// let standing = RoomStandingModel(room: room, own: me, capabilities: capabilities, reader: pool, feed: feed, scheduler: scheduler)
/// if case .invited(.acceptRefused(let refusal)) = standing.standing { bar.show(refusal) }
/// ```
package final class RoomStandingModel: Observable {
    /// The room.
    package let room: RoomId
    /// The live query.
    private let query: LiveQuery<RoomStandingDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The standing shown, once read.
    private var stored = RoomStanding.notRead

    /// The standing of the account of `own` in `room`, for an account whose capabilities are `capabilities` (their
    /// token access, read when the model is built, words a refusal; the window builds the model each time it shows the
    /// room).
    package init(
        room: RoomId, own: UserId, capabilities: LiveCapabilities, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling
    ) {
        self.room = room
        query = LiveQuery(
            definition: RoomStandingDefinition(),
            parameters: RoomStandingParameters(
                room: room, own: own, access: capabilities.current.tokenAccess, versions: capabilities.current.versions,
                sendsInEncryptedRooms: capabilities.current.availability(of: .sendInEncryptedRoom) == .offered), reader: reader, feed: feed,
            scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The standing shown.
    package var standing: RoomStanding {
        registrar.access(self, keyPath: \.standing)
        return stored
    }

    /// Takes one application of the query; a failed read keeps what was shown.
    private func applied(_ application: QueryApplication<RoomStanding>) {
        guard case .output(let standing, _) = application else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.standing) {
            stored = standing
        }
    }
}

/// Where the account stands in a room.
nonisolated package enum RoomStanding: Sendable, Equatable {
    /// Not read yet.
    case notRead
    /// Joined: the composer.
    case joined
    /// Joined to a room another replaced (its `m.room.tombstone`): the room no longer takes the account's messages, so a
    /// line naming the new room and Go to New Room take the composer's place.
    case replaced(ReplacedRoom)
    /// Joined to a room whose rules refuse the account its messages (its level below the message's, as in an
    /// announcement or server notices room, or a guest in an encrypted room on a server before v1.2): a line instead of
    /// the composer.
    case readOnly
    /// Joined, and this account's change turning the room's encryption on failed at the server and holds the room (DC
    /// 9.4): nothing is sent until the person tries again or keeps it unencrypted.
    case encryptionChangeFailed
    /// Invited: Accept and Decline.
    case invited(InviteStanding)
    /// Left after someone refused the account's request to join: "Your request to join wasn't accepted" instead of the
    /// composer, with Ask Again while the knock conditions hold ([C60]).
    case requestRefused(RefusedRequest)
    /// A recorded request awaiting a member's approval.
    case requestPending
    /// A ban leaves held history with no route to join.
    case banned
    /// A known ban where the account has no held history to clean up.
    case bannedWithoutHistory
    /// Left: the departure line and any route back.
    case left(DepartureLine, reentry: HeldRoomReentry = .none)
    /// Never joined: a public conversation anyone may read, stored so search covers it; a line says so and offers Join
    /// instead of the composer (owner 2026-11-22).
    case notJoined
    /// Nothing stored about a room's standing.
    case other
}

/// The entry the stored room facts permit after a departure.
nonisolated package enum HeldRoomReentry: Sendable, Equatable {
    /// No route to join is known to be available.
    case none
    /// The room accepts this member directly.
    case rejoin
    /// The room accepts a request for approval.
    case askToJoin
    /// The old conversation has been replaced.
    case successor
}

/// The room that replaced the shown one.
nonisolated package struct ReplacedRoom: Sendable, Equatable {
    /// The new room.
    package let successor: RoomId
    /// Whether the account has joined it already.
    package let joined: Bool

    /// A replacement from its parts.
    package init(successor: RoomId, joined: Bool) {
        self.successor = successor
        self.joined = joined
    }
}

/// A refused request to join as the bar shows it.
nonisolated package struct RefusedRequest: Sendable, Equatable {
    /// Who refused it: the sender of the `leave` over the account's `knock`, whose server is in the room, so a new
    /// request goes through it.
    package let refuser: UserId
    /// Whether the knock conditions hold (`KnockConditions`), so Ask Again is offered.
    package let askAgain: Bool

    /// A refusal from its parts.
    package init(refuser: UserId, askAgain: Bool) {
        self.refuser = refuser
        self.askAgain = askAgain
    }
}

/// An invite as its bar shows it.
nonisolated package enum InviteStanding: Sendable, Equatable {
    /// Nothing was tried, or the last Accept still runs; with who sent the invitation, when it names them.
    case open(InvitationParty?)
    /// The last Accept failed; the invite stays, and Decline settles the failure with it.
    case acceptRefused(JoinRefusal)
}

/// Who sent a pending invitation and what the account knows of them, for the bar that answers it (hostile-input A6):
/// the inviter as the invitation names them, whether the account shares a conversation with them, and someone else the
/// account knows whose name or picture they carry.
nonisolated package struct InvitationParty: Sendable, Equatable {
    /// The inviter.
    package let inviter: InvitingPerson
    /// What the account knows of them.
    package let standing: FabricSync.InviterStanding

    /// A party from its parts.
    package init(inviter: InvitingPerson, standing: FabricSync.InviterStanding) {
        self.inviter = inviter
        self.standing = standing
    }
}

/// A join the server refused, with the reason the account's access words it by (ES 1.4.7).
nonisolated package struct JoinRefusal: Sendable, Equatable {
    /// The failed intent.
    package let intent: IntentID
    /// Its end, which a member's wording follows.
    package let reason: TerminalReason
    /// The guest's reason; `notGuestSpecific` for a member, and for a guest's failure ES words as a member's.
    package let guest: GuestJoinFailure
    /// The account limit the server refused the join for, when the intent kept one (C-303).
    package let limit: RefusalLimit?

    /// A refusal from its parts.
    package init(intent: IntentID, reason: TerminalReason, guest: GuestJoinFailure, limit: RefusalLimit? = nil) {
        self.intent = intent
        self.reason = reason
        self.guest = guest
        self.limit = limit
    }
}

/// Reads why a join failed, for every surface that started one (the invite bar, a link, the directory, a preview).
nonisolated package enum JoinRefusals {
    /// The refusal of `failed` in `room` for the account of `own` whose token is of `access`; `known` adds what a source
    /// outside the store said of the room's guest access (a preview's or the directory's `guest_can_join`).
    package static func refusal(
        of failed: FailedJoin, in room: RoomId, own: UserId, access: TokenAccess, known: KnownGuestAccess, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> JoinRefusal {
        switch access {
        case .member:
            return JoinRefusal(intent: failed.intent, reason: failed.reason, guest: .notGuestSpecific, limit: failed.limit)
        case .guest:
            let knowledge = try GuestJoinKnowledge.read(room, account: own, in: snapshot).merging(known)
            return JoinRefusal(
                intent: failed.intent, reason: failed.reason, guest: GuestJoinFailure.classify(stored: failed.reason, knowledge: knowledge, server: own.server),
                limit: failed.limit)
        }
    }
}

/// The standing's live query: own membership, the room's lane and its state.
nonisolated package struct RoomStandingDefinition: LiveQueryDefinition {
    /// The definition.
    package init() {}

    /// Membership (the own membership and member events), outgoing (intent changes on the room's lane) and room state
    /// (the guest access a refusal is worded by, the join rule a refused request's Ask Again reads). An invitation's
    /// inviter standing (a shared conversation, someone they resemble) is read again with these; a conversation joined
    /// elsewhere meanwhile shows at the room's next change or the next time it is shown.
    package var interest: Set<InputKind> {
        [.membership, .outgoing, .roomState, .serverFacts]
    }

    /// Changes inside the room concern it.
    package func touches(_ changes: DirtySet, parameters: RoomStandingParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest, room: parameters.room)
    }

    /// The standing in one snapshot.
    package func read(_ parameters: RoomStandingParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomStanding {
        switch try RoomFacts(account: parameters.own).ownMembership(of: parameters.room, in: snapshot) {
        case .known(.joined):
            return try Self.joinedStanding(parameters, in: snapshot)
        case .known(.invited):
            guard case .failed(let failed) = try FailedJoins.newest(in: parameters.room, in: snapshot) else {
                let facts = RoomFacts(account: parameters.own)
                let party = try facts.invitingPerson(of: parameters.room, in: snapshot).map { person throws(StoreFailure) in
                    InvitationParty(inviter: person, standing: try facts.standing(of: person, in: snapshot))
                }
                return .invited(.open(party))
            }
            return .invited(
                .acceptRefused(
                    try JoinRefusals.refusal(
                        of: failed, in: parameters.room, own: parameters.own, access: parameters.access, known: .otherOrUnknown, snapshot: snapshot)))
        case .known(.left):
            let facts = RoomFacts(account: parameters.own)
            if let refuser = try facts.knockRefusal(of: parameters.room, in: snapshot) {
                let conditions = KnockConditions.hold(try facts.joinAccess(of: parameters.room, in: snapshot), versions: parameters.versions)
                return .requestRefused(RefusedRequest(refuser: refuser, askAgain: parameters.access == .member && conditions))
            }
            guard case .left(let line) = try RoomDepartures.read(parameters.room, own: parameters.own, access: parameters.access, in: snapshot) else {
                return .other
            }
            guard !line.withdrewRequest else {
                return .left(line)
            }
            return .left(line, reentry: try Self.reentry(parameters, facts: facts, in: snapshot))
        case .known(.knocked):
            return .requestPending
        case .known(.outsider):
            return .notJoined
        case .known(.banned):
            let hold = try RoomFacts(account: parameters.own).hold(of: parameters.room, in: snapshot)
            return hold == .notHeld ? .bannedWithoutHistory : .banned
        case .confirmedAbsent, .unknown, .unavailable:
            return .other
        }
    }

    /// C60's join conditions for held rooms, using the same stored version, join rule and allow list as the sidebar.
    private static func reentry(_ parameters: RoomStandingParameters, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> HeldRoomReentry
    {
        if try RoomUpgradeLinks.read(parameters.room, account: parameters.own, in: snapshot).successor != nil {
            return .successor
        }
        guard case .known(let access) = try facts.joinAccess(of: parameters.room, in: snapshot) else {
            return .none
        }
        let stored = try ServerFactsRecord.read(in: snapshot)
        let versions = if case .recorded(let facts) = stored, case .known = facts.versions { facts.versions } else { parameters.versions }
        if case .known(let advertised) = ServerRoomVersions.from(stored.capabilities), !advertised.lists(access.version) {
            return .none
        }
        if case .guest = parameters.access, case .known(.forbidden) = try RoomGuestAccess.read(of: parameters.room, in: snapshot) {
            return .none
        }
        switch access.rule {
        case .publicRoom:
            return .rejoin
        case .knock:
            return parameters.access == .member && KnockConditions.hold(.known(access), versions: versions) ? .askToJoin : .none
        case .restricted(let allowed):
            guard access.offered.contains(.restricted), Self.advertises(versions, minor: 2) else {
                return .none
            }
            return try containsMembership(allowed, facts: facts, in: snapshot) ? .rejoin : .none
        case .knockRestricted(let allowed):
            guard KnockConditions.hold(.known(access), versions: versions) else {
                return .none
            }
            if try containsMembership(allowed, facts: facts, in: snapshot) {
                return .rejoin
            }
            return parameters.access == .member ? .askToJoin : .none
        case .invite, .unrecognised:
            return .none
        }
    }

    /// A restricted room names accounts in particular rooms or spaces.
    private static func containsMembership(_ rooms: [RoomId], facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        for room in rooms {
            if case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) {
                return true
            }
        }
        return false
    }

    /// A server that advertises versions must offer the version of the join rule.
    private static func advertises(_ versions: Knowledge<SupportedVersions>, minor: Int) -> Bool {
        guard case .known(let known) = versions else {
            return true
        }
        return known.advertises(atLeast: MatrixVersion(major: 1, minor: minor))
    }

    /// The standing in a joined room: replaced when its state names a new room, read-only where its rules refuse the
    /// account a message (an unknown answer keeps the composer, for the server to decide), joined otherwise.
    private static func joinedStanding(_ parameters: RoomStandingParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomStanding {
        if let successor = try RoomUpgradeLinks.read(parameters.room, account: parameters.own, in: snapshot).successor {
            return .replaced(ReplacedRoom(successor: successor.room, joined: successor.isJoined))
        }
        let rules = try RoomFacts(account: parameters.own).capabilities(of: parameters.room, in: snapshot)
        if let message = try? EventType("m.room.message"), case .denied = rules.send(message) {
            return .readOnly
        }
        if !parameters.sendsInEncryptedRooms, rules.encryption == .encrypted {
            return .readOnly
        }
        if try FailedEncryptionChange.failure(in: parameters.room, in: snapshot) != nil {
            return .encryptionChangeFailed
        }
        return .joined
    }

    /// The standing as read.
    package func build(_ page: RoomStanding, parameters: RoomStandingParameters, prior: Prior<RoomStanding>) -> RoomStanding {
        page
    }
}

/// Which room's standing, for which account.
nonisolated package struct RoomStandingParameters: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The account's user.
    package let own: UserId
    /// The account's token access.
    package let access: TokenAccess
    /// The versions the account's server advertises, which a refused request's knock conditions read.
    package let versions: Knowledge<SupportedVersions>
    /// Whether the account may send in an encrypted room (a guest only from v1.2, ES 1.4.7).
    package let sendsInEncryptedRooms: Bool
}
