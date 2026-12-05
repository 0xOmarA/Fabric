package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// The room facts EI reads inside its transactions: DC's implementation of `RoomFactsSource` (backbone 10.2,
/// G2; DC 21.1; EI D1): encryption, members with completeness, recipients, history visibility, own membership
/// with the inviter, and the room version.
///
/// Every answer keeps unknown apart from absent (backbone 5.5): a state key missing from a room whose coverage
/// proves it absent is `confirmedAbsent`, missing anywhere else is `unknown`, and a key whose content is
/// invalid reads exactly like a missing one (C47). The protocol itself is declared in FabricE2EE (the lowest
/// consuming level); this type provides its functions so the conformance is a forwarding extension.
///
/// ```swift
/// let facts = RoomFacts(account: account)
/// switch try facts.recipients(of: room, in: txn) {
/// case .known(let recipients): ...       // share with recipients.joined + recipients.invited
/// case .unknown, .unavailable, .confirmedAbsent: ...   // fetch members first (C17)
/// }
/// ```
package struct RoomFacts: Sendable {
    /// The account's own user.
    package let account: UserId

    /// Facts read for `account`.
    package init(account: UserId) {
        self.account = account
    }

    /// The room's sticky encryption state; a room the store has never seen is `unknown`.
    package func encryption<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> RoomEncryption
    {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return .unknown
        }
        return try RoomEncryptionStore.encryption(of: nid, in: txn)
    }

    /// The room's member index with its completeness (DC 9.3).
    package func members<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> MemberSet {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return MemberSet(members: [], completeness: .partial(.notYetLoaded))
        }
        return MemberSet(members: try txn.query(RoomMembersQuery.byRoom, Parameters(nid)), completeness: meta.memberCoverage)
    }

    /// Who an encrypted event must be shared with (EI 1.17): the joined members, plus the invited ones unless
    /// history visibility is `joined`, from a complete member list only, and `unknown` while the room awaits a state
    /// refresh because a `state_after` lagged its own timeline for a member or the history visibility (DC 6.10): the
    /// list or the visibility may be the old one, so nothing is shared until the refreshed state decides.
    ///
    /// While the visibility is not known the invited members are left out, which can only withhold keys from
    /// someone the room may not want to read history, never share with them.
    package func recipients<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> Knowledge<RecipientSet>
    {
        if try awaitsStateRefresh(of: room, in: txn) {
            return .unknown(.partialData)
        }
        let set = try members(of: room, in: txn)
        if case .partial(let reason) = set.completeness {
            return .unknown(reason)
        }
        let invitedPolicy = InvitedRecipients(try historyVisibility(of: room, in: txn))
        let joined = set.members.filter { $0.membership == .join }.map(\.user)
        let invited: [UserId] =
            switch invitedPolicy {
            case .included: set.members.filter { $0.membership == .invite }.map(\.user)
            case .excludedByJoinedVisibility, .excludedVisibilityUnknown: []
            }
        return .known(RecipientSet(joined: joined, invited: invited, invitedPolicy: invitedPolicy))
    }

    /// The room's `m.room.history_visibility` as stated; `confirmedAbsent` means the spec default `shared`
    /// applies (`history_visibility.md`). `unknown` while the room awaits a state refresh (DC 6.10): a `state_after`
    /// lagged its own timeline, which may carry a newer visibility, so the `shared_history` flag of a new session, the
    /// rotation on a visibility change and a history share on invite (EI 1.19, 1.30) never act on the old one.
    package func historyVisibility<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> Knowledge<HistoryVisibility>
    {
        if try awaitsStateRefresh(of: room, in: txn) {
            return .unknown(.partialData)
        }
        switch try state(StateTypes.historyVisibility, of: room, in: txn) {
        case .content(let view):
            guard let content = try? HistoryVisibilityContent(json: view) else {
                return .unknown(.partialData)
            }
            return .known(content.historyVisibility)
        case .absent(let absence):
            return absence.knowledge()
        }
    }

    /// Whether the room's encryption waits for a state refresh: a stream delta's `state_after` lacked a later event its
    /// own timeline carries for a member or the history visibility, and no complete snapshot fetched after it has landed
    /// (`RoomStateCoverage.awaitsRefresh`, DC 6.10). An encrypted send waits instead of reading the members itself.
    package func awaitsStateRefresh<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return false
        }
        return meta.stateCoverage.awaitsRefresh
    }

    /// The live state refresh the room's encryption waits for (`awaitsStateRefresh`), whose snapshot decides the
    /// recipients and the history visibility again; `nil` when the room waits for none, or when no refresh is live to
    /// end the wait (one refused by the server), so nothing can wait for it.
    package func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        guard try awaitsStateRefresh(of: room, in: txn) else {
            return nil
        }
        return try RefreshRoomStateKind.live(of: room, in: txn)
    }

    /// Whether the stripped state of `room`'s invite or knock shows `m.room.encryption` (agent access 4.10): an invited
    /// room has no current state yet, so its stripped state is all that tells a grant without encrypted conversations
    /// to hide it. `false` when the store holds no invite or knock row for the room.
    package func strippedStateShowsEncryption<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), let invite = try txn.query(InviteRowQuery.byRoom, nid).first else {
            return false
        }
        return StrippedState(bytes: invite.stripped).content(type: StateTypes.encryption) != nil
    }

    /// What the current state's `m.room.join_rules` says (DESIGN.md C34's row glyph): `.absent` when the room's
    /// state is known to hold no readable rule, `.notKnown` while its state has not loaded the rule.
    package func joinRule<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> JoinRuleReading {
        switch try state(StateTypes.joinRules, of: room, in: txn) {
        case .content(let content): (try? content["join_rule"]?.string()).map(JoinRuleReading.rule) ?? .absent
        case .absent(.confirmed): .absent
        case .absent(.unknown): .notKnown
        }
    }

    /// Who created `room` and when, as its intro says it ("You created this room yesterday."): the sender of its current
    /// state's `m.room.create`, the room's creator in every room version, and that event's `origin_server_ts`; nil while
    /// the store holds no readable create event for the room.
    package func creation<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> RoomCreationEvent? {
        guard case .interned(let nid) = try txn.lookup(room), let row = try txn.query(StateContentQuery.byKey, Parameters(nid, StateTypes.create, "")).first,
            try row.validContent() != nil
        else {
            return nil
        }
        let root = try StoredEventBytes(bytes: row.raw).root()
        guard let creator = try? root.decode(UserId.self, at: "sender"), let milliseconds = try? root.decode(Int64.self, at: "origin_server_ts") else {
            return nil
        }
        return RoomCreationEvent(creator: creator, at: WireNumber.pinnedInstant(milliseconds))
    }

    /// What the stripped state of `room`'s invite or knock says of its `m.room.join_rules` (DESIGN.md C34's row glyph
    /// for an invitation, which has no current state yet): `.notKnown` when it leaves the rule out, or when the store
    /// holds no invite or knock row for the room.
    package func strippedJoinRule<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> JoinRuleReading {
        guard case .interned(let nid) = try txn.lookup(room), let invite = try txn.query(InviteRowQuery.byRoom, nid).first else {
            return .notKnown
        }
        let stripped = StrippedState(bytes: invite.stripped).content(type: StateTypes.joinRules)
        return (try? stripped?["join_rule"]?.string()).map(JoinRuleReading.rule) ?? .notKnown
    }

    /// The name of whoever invited the account to `room`, as an invitation's row previews it ("Sam Taylor invited you",
    /// DESIGN.md C34): the display name the stripped state's member event gives them, else their user ID (DC 9.2's
    /// fallbacks); nil for a room that is no pending invitation or whose invite names no inviter.
    package func inviterName<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> String? {
        guard case .interned(let nid) = try txn.lookup(room), let invite = try txn.query(InviteRowQuery.byRoom, nid).first, invite.kind == .invite,
            let inviter = try txn.query(InviterQuery.byRoom, Parameters(nid)).first?.inviter
        else {
            return nil
        }
        let member = StrippedState(bytes: invite.stripped).content(type: StateTypes.member, stateKey: inviter.rawValue)
        let name = member.flatMap { try? MemberContent(json: $0) }?.displayName.map { String($0.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()) }
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? inviter.rawValue
    }

    /// The user's own membership, with the inviter of an invite (DC 9.1, 9.2).
    package func ownMembership<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> Knowledge<OwnMembershipFact>
    {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return .unknown(.notYetLoaded)
        }
        switch meta.ownMembership {
        case .joined: return .known(.joined)
        case .knocked: return .known(.knocked)
        case .left: return .known(.left)
        case .banned: return .known(.banned)
        case .outsider: return .known(.outsider)
        case .invited:
            let inviter = try txn.query(InviterQuery.byRoom, Parameters(nid)).first?.inviter
            return .known(.invited(inviter: inviter.map(InviterFact.named) ?? .notNamed))
        }
    }

    /// Whether the account's request to join `room` was refused (`knockRefusal(of:in:)` names someone).
    package func knockRefused<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> Bool {
        try knockRefusal(of: room, in: txn) != nil
    }

    /// Who refused the account's request to join `room`, if someone did: its own membership is `left`, and its own member
    /// event in the room's state is a `leave` another user sent over its `knock` (`_index.md` "Knocking on rooms": a
    /// knock is rejected by kicking the user). The previous membership is the one the event's `unsigned.prev_content`
    /// states, else the one the store held when the leave arrived, which ingest records in `refused_knock`
    /// (`KnockRefusals`), so a server that leaves `prev_content` out still reads as a refusal. DESIGN 3.16.2's directory
    /// row and [C60]'s bar read it as "Your request to join wasn't accepted". A leave the user sent (a withdrawn
    /// request), a leave over an invite (a rescinded invitation) or a removal are not refusals; a room the store never
    /// saw was never refused.
    package func knockRefusal<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> UserId? {
        guard case .known(.left) = try ownMembership(of: room, in: txn), case .interned(let nid) = try txn.lookup(room),
            let row = try txn.query(StateContentQuery.byKey, Parameters(nid, StateTypes.member, account.rawValue)).first,
            let content = try row.validContent(), let member = try? MemberContent(json: content), member.membership == .leave
        else {
            return nil
        }
        guard let root = try? RawJSON(bytes: row.raw).document().root, let rawSender = try? root.member("sender").string(),
            rawSender != account.rawValue, let sender = try? UserId(rawSender)
        else {
            return nil
        }
        if let previous = try? root.member("unsigned").member("prev_content").member("membership").string() {
            return MembershipState(wireValue: previous) == .knock ? sender : nil
        }
        return try KnockRefusals.recorded(nid, in: txn) ? sender : nil
    }

    /// Whether the room list holds the room after the user was removed or banned (DC 10.5), with the kind, the
    /// membership event's sender and its stated reason: the fact beside `ownMembership` that the Conversation menu,
    /// Details and the composer bar read for a `left` or `banned` room. A room the store has never seen is not held.
    package func hold<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure) -> RoomHold {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return .notHeld
        }
        return try HeldRooms.hold(of: nid, in: txn)
    }

    /// The room version named by the room's `m.room.create` (version 1 when it names none).
    package func roomVersion<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in txn: borrowing T) throws(StoreFailure)
        -> Knowledge<RoomVersion>
    {
        switch try state(StateTypes.create, of: room, in: txn) {
        case .content(let view):
            return StateValidationRules.version(of: view).map(Knowledge.known) ?? .unknown(.partialData)
        case .absent(let absence):
            return absence.knowledge()
        }
    }

    /// The content of the room's state key `type` with state key `""`, or what its absence means; stored bytes
    /// that no longer parse are `corruptRow`, not an absent key.
    package func state<T: RoomStateQuerying & ~Copyable>(_ type: String, stateKey: String = "", of room: RoomId, in txn: borrowing T)
        throws(StoreFailure) -> StateKeyReading
    {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return .absent(.unknown(.notYetLoaded))
        }
        if let content = try txn.query(StateContentQuery.byKey, Parameters(nid, type, stateKey)).first?.validContent() {
            return .content(content)
        }
        guard type != StateTypes.member else {
            return .absent(meta.memberCoverage.memberAbsence)
        }
        guard let eventType = try? EventType(type) else {
            return .absent(.unknown(.partialData))
        }
        return .absent(meta.stateCoverage.absence(of: eventType))
    }
}

/// Who created a room and when, from its `m.room.create` (`RoomFacts.creation(of:in:)`).
package struct RoomCreationEvent: Sendable, Equatable {
    /// The creator: the create event's sender.
    package let creator: UserId
    /// The create event's server time.
    package let at: ServerInstant

    /// A creation from its parts.
    package init(creator: UserId, at: ServerInstant) {
        self.creator = creator
        self.at = at
    }
}

/// A room's member index with its completeness (backbone 5.5 "Member list").
package struct MemberSet: Sendable, Equatable {
    /// Every indexed member with the membership its current member event states.
    package let members: [MemberRecord]
    /// Whether the index is the complete member list.
    package let completeness: Completeness

    /// A member set from its parts.
    package init(members: [MemberRecord], completeness: Completeness) {
        self.members = members
        self.completeness = completeness
    }
}

/// The users an encrypted event's room key goes to.
package struct RecipientSet: Sendable, Equatable {
    /// Joined members.
    package let joined: [UserId]
    /// Invited members, when the history visibility lets them read the event.
    package let invited: [UserId]
    /// Why the invited members are, or are not, included.
    package let invitedPolicy: InvitedRecipients

    /// A recipient set from its parts.
    package init(joined: [UserId], invited: [UserId], invitedPolicy: InvitedRecipients) {
        self.joined = joined
        self.invited = invited
        self.invitedPolicy = invitedPolicy
    }
}

/// Whether invited members receive room keys (EI 1.17; spec "History visibility").
package enum InvitedRecipients: Sendable, Equatable {
    /// Included: the visibility, or the `shared` default, lets invitees read the event.
    case included(HistoryVisibility)
    /// Excluded: the visibility is `joined`.
    case excludedByJoinedVisibility
    /// Excluded: the visibility is not known yet.
    case excludedVisibilityUnknown(UnknownReason)

    /// The policy for a room's history visibility.
    init(_ visibility: Knowledge<HistoryVisibility>) {
        switch visibility {
        case .known(.joined): self = .excludedByJoinedVisibility
        case .known(let value): self = .included(value)
        case .confirmedAbsent: self = .included(.shared)
        case .unknown(let reason): self = .excludedVisibilityUnknown(reason)
        case .unavailable: self = .excludedVisibilityUnknown(.notYetLoaded)
        }
    }
}

/// The user's own membership as EI reads it (EI D1 "own membership with the inviter").
package enum OwnMembershipFact: Sendable, Equatable {
    /// Joined.
    case joined
    /// Invited, by the inviter the stripped state named.
    case invited(inviter: InviterFact)
    /// Knocked.
    case knocked
    /// Left, kicked or rejected.
    case left
    /// Banned.
    case banned
    /// Never joined: a public room read without joining because anyone may read its history.
    case outsider
}

/// Who sent an invite.
package enum InviterFact: Sendable, Equatable {
    /// The sender of the own invite member event in the stripped state.
    case named(UserId)
    /// The stripped state did not name one.
    case notNamed
}

/// A state key's content, or what its absence means under the room's coverage.
package enum StateKeyReading: Sendable {
    /// A valid content object.
    case content(JSONView)
    /// No row, or a row whose content is invalid.
    case absent(StateKeyAbsence)
}

/// What a room's join rule is known to be (`RoomFacts.joinRule(of:in:)`).
package enum JoinRuleReading: Sendable, Hashable {
    /// The rule's wire value, a rule Fabric does not know included.
    case rule(String)
    /// The room's state is known to hold no readable rule.
    case absent
    /// Nothing tells the rule yet: an invitation whose stripped state leaves it out, or state not loaded.
    case notKnown
}

/// Member keys are covered by the member list's completeness, not by the state coverage: a lazy-loaded
/// snapshot is complete for every type except members (DC 6.2, 6.7).
extension Completeness {
    /// What a missing member key means.
    var memberAbsence: StateKeyAbsence {
        switch self {
        case .complete: .confirmed
        case .partial(let reason): .unknown(reason)
        }
    }
}

/// Absences as backbone 5.5 knowledge.
extension StateKeyAbsence {
    /// The absence as backbone 5.5's `Knowledge`.
    func knowledge<Value: Sendable>() -> Knowledge<Value> {
        switch self {
        case .confirmed: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        }
    }
}
