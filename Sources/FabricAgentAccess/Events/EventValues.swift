package import FabricCore
package import FabricJSON
internal import FabricMCP
package import FabricSync

/// An event kind's wire name in filters and results (agent access 8.3): `message`, `messages_missing`.
package struct EventKindName: Sendable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    /// The name.
    package let rawValue: String

    /// A name from a literal in a kind's file.
    package init(stringLiteral value: String) {
        rawValue = value
    }

    /// A name from text.
    package init(_ text: String) {
        rawValue = text
    }

    /// Whether the name is snake_case of 1 to 64 characters, as tool and field names are.
    package var isValid: Bool {
        FieldName.isValid(rawValue)
    }

    /// Names sort by their text.
    package static func < (lhs: EventKindName, rhs: EventKindName) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The name.
    package var description: String {
        rawValue
    }
}

/// What changed in an `m.room.member` event (agent access 8.3): the closed set the member kinds discriminate on.
package enum MemberChange: String, Sendable, Hashable, CaseIterable {
    /// The display name changed and the membership stayed `join`.
    case displayName
    /// The membership changed, other than to an invitation of the user.
    case membership
    /// The avatar changed.
    case avatar
    /// The user's own membership became an invitation: established only for an own membership row, so `invite` and
    /// `membership_changed` (the user's own leave, kick or ban) read that source with disjoint discriminators.
    case invitation
}

/// An event's relation (agent access 8.3): `m.relates_to.rel_type`, or none.
package enum EventRelation: String, Sendable, Hashable, CaseIterable {
    /// No relation.
    case none
    /// `m.replace`: an edit.
    case replace
    /// `m.annotation`: a reaction.
    case annotation
    /// `m.thread`.
    case thread
    /// `m.reference`.
    case reference
}

/// The closed set of discriminators the framework evaluates over an arrival (agent access 8.3), for two kinds that read
/// one event type. A new discriminator is one case here and its evaluation in `JournalArrival.facts`, caught by AA-T17.
package enum ArrivalDiscriminator: Sendable, Hashable {
    /// Every arrival of the filter's sources and types.
    case any
    /// `m.room.member` events whose change is one of these.
    case memberChange(Set<MemberChange>)
    /// Events whose relation is one of these.
    case relation(Set<EventRelation>)
    /// `m.room.message` events whose `msgtype` is one of these.
    case msgtype(Set<String>)

    /// Whether no arrival can satisfy both: only two discriminators of one case with no value in common are disjoint;
    /// discriminators of different cases may hold for one arrival together, so they overlap.
    func isDisjoint(from other: ArrivalDiscriminator) -> Bool {
        switch (self, other) {
        case (.memberChange(let a), .memberChange(let b)): a.isDisjoint(with: b)
        case (.relation(let a), .relation(let b)): a.isDisjoint(with: b)
        case (.msgtype(let a), .msgtype(let b)): a.isDisjoint(with: b)
        case (.any, _), (_, .any), (.memberChange, _), (.relation, _), (.msgtype, _): false
        }
    }

    /// Which case this is, so a test can name every case and the compiler finds a case added without one (AA-T17).
    package var form: ArrivalDiscriminatorForm {
        switch self {
        case .any: .any
        case .memberChange: .memberChange
        case .relation: .relation
        case .msgtype: .msgtype
        }
    }

    /// Whether `facts` satisfy this discriminator; a fact the reader could not establish satisfies only `.any`.
    func holds(for facts: ArrivalFacts) -> Bool {
        switch self {
        case .any: true
        case .memberChange(let changes): facts.memberChange.map(changes.contains) ?? false
        case .relation(let relations): facts.relation.map(relations.contains) ?? false
        case .msgtype(let types): facts.msgtype.map(types.contains) ?? false
        }
    }
}

/// The cases of `ArrivalDiscriminator` without their values (agent access 8.3): AA-T17 builds a discriminator of each
/// and checks its evaluation, so a new case with no evaluator, or one that answers the same for every arrival, fails.
package enum ArrivalDiscriminatorForm: Sendable, Hashable, CaseIterable {
    /// `ArrivalDiscriminator.any`.
    case any
    /// `ArrivalDiscriminator.memberChange`.
    case memberChange
    /// `ArrivalDiscriminator.relation`.
    case relation
    /// `ArrivalDiscriminator.msgtype`.
    case msgtype
}

/// The journal rows a kind is built from (agent access 8.3): sources, event types (empty for a source whose rows carry
/// none, a gap) and a discriminator. A pure value, so the catalog checks that kinds do not overlap.
package struct ArrivalFilter: Sendable, Hashable {
    /// The sources.
    package let sources: Set<ArrivalSource>
    /// The event types; empty matches every type of the sources.
    package let types: Set<String>
    /// The discriminator.
    package let discriminator: ArrivalDiscriminator

    /// A filter of its parts.
    package init(sources: Set<ArrivalSource>, types: Set<String>, discriminator: ArrivalDiscriminator = .any) {
        self.sources = sources
        self.types = types
        self.discriminator = discriminator
    }

    /// Room events (placed or settled) of `types`.
    package static func roomEvent(_ types: Set<String>, _ discriminator: ArrivalDiscriminator = .any) -> ArrivalFilter {
        ArrivalFilter(sources: [.roomEvent, .settle], types: types, discriminator: discriminator)
    }

    /// Changes of the user's own membership.
    package static func ownMembership(_ discriminator: ArrivalDiscriminator = .any) -> ArrivalFilter {
        ArrivalFilter(sources: [.ownMembership], types: ["m.room.member"], discriminator: discriminator)
    }

    /// Gaps placed after the horizon.
    package static let gap = ArrivalFilter(sources: [.gap], types: [])

    /// To-device events of `types`.
    package static func toDevice(_ types: Set<String>) -> ArrivalFilter {
        ArrivalFilter(sources: [.toDevice], types: types)
    }

    /// Account-data documents of `types`.
    package static func accountData(_ types: Set<String>) -> ArrivalFilter {
        ArrivalFilter(sources: [.accountData], types: types)
    }

    /// Whether one arrival could match both filters (5.8's overlap check): a shared source, a shared type (an empty set
    /// shares every type) and discriminators that are not disjoint.
    package func overlaps(_ other: ArrivalFilter) -> Bool {
        guard !sources.isDisjoint(with: other.sources) else {
            return false
        }
        guard types.isEmpty || other.types.isEmpty || !types.isDisjoint(with: other.types) else {
            return false
        }
        return !discriminator.isDisjoint(from: other.discriminator)
    }

    /// Whether `arrival` matches.
    package func matches(_ arrival: JournalArrival) -> Bool {
        guard let source = arrival.source, sources.contains(source) else {
            return false
        }
        guard types.isEmpty || types.contains(arrival.type) else {
            return false
        }
        return discriminator.holds(for: arrival.facts)
    }

    /// Whether the filter reads room events, so a waiter for it also learns of gaps (8.3: `messages_missing` is implied).
    var readsRoomEvents: Bool {
        sources.contains(.roomEvent) || sources.contains(.settle)
    }
}

/// What the journal's reader established about an arrival beyond its row (agent access 8.3): the facts the closed
/// discriminators read. `nil` where the reader could not tell (the event is not in the store), so only `.any` matches.
package struct ArrivalFacts: Sendable, Hashable {
    /// What an `m.room.member` event changed.
    package let memberChange: MemberChange?
    /// The event's relation.
    package let relation: EventRelation?
    /// An `m.room.message` event's `msgtype`.
    package let msgtype: String?
    /// Whether the event is the `m.room.encryption` that turns encryption on in its room (4.10 "Mid-session"): the one
    /// the store's sticky encryption state took the room's settings from (`ArrivalEventParts.turnsEncryptionOn`, DC
    /// 9.4). Any later one, sent again in a room already encrypted or after the first was redacted, is not, whatever
    /// its `unsigned.prev_content` says or leaves out, so it hides nothing a grant showed.
    package let turnsEncryptionOn: Bool

    /// Facts of their parts.
    package init(memberChange: MemberChange? = nil, relation: EventRelation? = nil, msgtype: String? = nil, turnsEncryptionOn: Bool = false) {
        self.memberChange = memberChange
        self.relation = relation
        self.msgtype = msgtype
        self.turnsEncryptionOn = turnsEncryptionOn
    }

    /// Nothing established.
    package static let unknown = ArrivalFacts()

    /// The facts of a journal row of `source` whose stored event read as `parts`: the event's facts, an own
    /// membership row's change to `invite` being an `invitation`; for an own membership row with no event (an
    /// invitation the ledger recorded from its stripped state, 8.2) an invitation; nothing for any other row.
    package static func of(_ parts: ArrivalEventParts?, source: ArrivalSource?) -> ArrivalFacts {
        guard let parts else {
            return source == .ownMembership ? ArrivalFacts(memberChange: .invitation) : .unknown
        }
        let facts = ArrivalFacts(parts: parts)
        guard source == .ownMembership, facts.memberChange == .membership, parts.contentText("membership") == "invite" else {
            return facts
        }
        return ArrivalFacts(memberChange: .invitation, relation: facts.relation, msgtype: facts.msgtype, turnsEncryptionOn: facts.turnsEncryptionOn)
    }

    /// The facts of a stored event's parts: what an `m.room.member` event changed against the content it replaced
    /// (the membership, else the display name, else the avatar; a first member event changes the membership), the
    /// relation (`none` without `m.relates_to`, `nil` for a relation the closed set does not name), the `msgtype`, and
    /// whether the store recorded the event as the one that turned encryption on in its room.
    package init(parts: ArrivalEventParts) {
        var change: MemberChange?
        if parts.type == "m.room.member" {
            if parts.previousText("membership") == nil || parts.previousText("membership") != parts.contentText("membership") {
                change = .membership
            } else if parts.previousText("displayname") != parts.contentText("displayname") {
                change = .displayName
            } else if parts.previousText("avatar_url") != parts.contentText("avatar_url") {
                change = .avatar
            }
        }
        let relation: EventRelation? =
            switch parts.relation {
            case .none: EventRelation.none
            case "m.replace": .replace
            case "m.annotation": .annotation
            case "m.thread": .thread
            case "m.reference": .reference
            case .some: nil
            }
        self.init(memberChange: change, relation: relation, msgtype: parts.msgtype, turnsEncryptionOn: parts.turnsEncryptionOn)
    }
}

/// One journal row as the hub hands it to the kinds (agent access 8.4): its account, the row's columns and the facts
/// read for it.
package struct JournalArrival: Sendable, Hashable {
    /// The account whose journal holds the row.
    package let account: AccountKey
    /// The sequence on the account's journal.
    package let seq: Int64
    /// Where it came from; a code a newer build wrote is `nil`, which no filter matches.
    package let source: ArrivalSource?
    /// Its event type (empty for a gap).
    package let type: String
    /// Its room.
    package let room: RoomId?
    /// Its event.
    package let event: EventId?
    /// Its sender.
    package let sender: UserId?
    /// Its flags.
    package let flags: ArrivalFlags
    /// The facts the discriminators read.
    package let facts: ArrivalFacts
    /// When it arrived on the account's homeserver clock, when known.
    package let at: ServerInstant?

    /// An arrival from its parts.
    package init(
        account: AccountKey, seq: Int64, source: ArrivalSource?, type: String, room: RoomId?, event: EventId?, sender: UserId?, flags: ArrivalFlags,
        facts: ArrivalFacts = .unknown, at: ServerInstant? = nil
    ) {
        self.account = account
        self.seq = seq
        self.source = source
        self.type = type
        self.room = room
        self.event = event
        self.sender = sender
        self.flags = flags
        self.facts = facts
        self.at = at
    }

    /// The arrival of a journal row `record` of `account`, as the production reader makes it.
    package init(account: AccountKey, record: ArrivalRecord, facts: ArrivalFacts = .unknown, at: ServerInstant? = nil) {
        self.init(
            account: account, seq: record.seq, source: record.source, type: record.type, room: record.room, event: record.event, sender: record.sender,
            flags: record.flags, facts: facts, at: at)
    }
}

/// Which version of an event an event reports (agent access 8.3): as placed, or as decrypted from a settle row.
package enum EventRevision: String, Sendable, Hashable {
    /// As placed.
    case placed
    /// Derived from a settle row after a late decryption.
    case decrypted
}

/// One event as every route carries it (agent access 8.3): the common fields and the kind's payload. Built only by the
/// hub; identifiers are the account's own or the arrival's, and the payload is the kind's typed output.
package struct AccessEvent: Sendable, Hashable {
    /// The kind.
    package let kind: EventKindName
    /// The account, by its user ID.
    package let account: UserId
    /// The account's key, for routing.
    package let accountKey: AccountKey
    /// The conversation, absent for a non-timeline arrival without a room.
    package let conversation: RoomId?
    /// The sender, when the arrival has one.
    package let sender: UserId?
    /// When it arrived on the account's homeserver clock.
    package let at: ServerInstant?
    /// The event, when the arrival is one.
    package let eventID: EventId?
    /// A link to the event, the window's Copy Link's, when the arrival names a conversation and an event.
    package var link: PermalinkText? = nil
    /// Placed or decrypted.
    package let revision: EventRevision
    /// The kind's payload.
    package let payload: JSONValue
    /// The journal sequence it came from.
    package let seq: Int64

    /// The same event with `payload`, for a folded event's count (8.3).
    func withPayload(_ payload: JSONValue) -> AccessEvent {
        AccessEvent(
            kind: kind, account: account, accountKey: accountKey, conversation: conversation, sender: sender, at: at, eventID: eventID, link: link,
            revision: revision, payload: payload, seq: seq)
    }

    /// The wire object: the common fields, then the payload's members.
    package var jsonValue: JSONValue {
        var object: JSONObject = [
            "kind": .string(kind.rawValue), "account": .string(account.rawValue), "revision": .string(revision.rawValue),
        ]
        if let conversation {
            object["conversation"] = ["id": .string(conversation.rawValue)]
        }
        if let sender {
            object["sender"] = ["id": .string(sender.rawValue)]
        }
        if let at {
            object["at"] = .number(JSONNumber(at.milliseconds))
        }
        if let eventID {
            object["event_id"] = .string(eventID.rawValue)
        }
        if let link {
            object["link"] = .string(link.text)
        }
        if case .object(let members) = payload {
            for member in members.members where object[member.key] == nil {
                object[member.key] = member.value
            }
        }
        return .object(object)
    }
}
