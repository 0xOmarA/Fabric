package import FabricCore
package import FabricJSON
internal import FabricMCP
package import FabricSync

/// A kind of event agents can wait for or be told about (agent access 8.3). Registered in the catalog like a tool: a
/// conforming type in `Events/Kinds/` is its whole registration, and the generated index lists it.
///
/// One arrival gives at most one event: the catalog tries a kind before every kind it refines and refuses two kinds
/// whose arrival filters overlap unless one refines the other, so adding a kind never moves arrivals away from an
/// existing kind's waiters.
package protocol AccessEventKind: Sendable {
    /// The payload beyond the common fields.
    associatedtype Payload: ToolOutput
    /// Wire name in filters and results.
    static var name: EventKindName { get }
    /// One line for `wait_for_events`' `kinds` documentation.
    static var summary: StaticString { get }
    /// A broader kind this one refines: waiting for the broader kind also returns this one.
    static var refines: EventKindName? { get }
    /// The journal rows it is built from.
    static var arrivals: ArrivalFilter { get }
    /// Builds the payload for one arrival, or `nil` when the arrival is not this kind. Store reads only, through the
    /// reads the hub hands it (6.0).
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload?
    /// Resources whose content this event changes (`resources/updated`, 8.6).
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI]
    /// Whether it changes the conversation list (`resources/list_changed`).
    static var changesConversationList: Bool { get }
    /// Whether it may be pushed on a Claude Code channel, and its Fabric-written line (8.7); `nil` never pushes. `account`
    /// is the user's own account when its ID passes the strict grammar (`nil` otherwise: the line says "your account"),
    /// and `reads` answers what the kind's push rule needs (a message is pushed only in a direct chat the user joined
    /// with its sender).
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine?
    /// How its arrivals fold within one result (8.3): `display_name_changed` folds one person's rename to one name seen
    /// in many conversations into one event that counts them. Most kinds never fold, the default.
    static var folding: EventFolding<Payload> { get }
}

extension AccessEventKind {
    /// A kind stands alone unless it declares which broader kind it refines.
    package static var refines: EventKindName? { nil }

    /// Only kinds that explicitly supply a channel line can push one.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }

    /// Each arrival is its own event unless the kind declares a fold.
    package static var folding: EventFolding<Payload> {
        .never
    }
}

/// How a kind's events fold within one result (agent access 8.3). The hub folds after the ignore list and the grant
/// view have dropped arrivals, so a folded count counts only what the client may see (4.10).
package enum EventFolding<Payload: Sendable>: Sendable {
    /// Every arrival is its own event.
    case never
    /// Events of one account whose payloads give the same key become one event: the first one's common fields and its
    /// payload rebuilt by `counted` with how many events folded into it.
    case byKey(key: @Sendable (Payload) -> EventFoldKey, counted: @Sendable (Payload, Int) -> Payload)
}

/// What makes two events of one kind and account the same folded event (agent access 8.3): for a rename, the person and
/// the new name.
package struct EventFoldKey: Sendable, Hashable {
    /// The parts compared.
    let parts: [String]

    /// A key of its parts, in order.
    package init(_ parts: String...) {
        self.parts = parts
    }
}

/// The store reads a kind's derivation may make (agent access 8.3, 6.0): the account's own store, read-only.
package protocol DerivationReads: Sendable {
    /// The account the arrival belongs to.
    var account: AccountKey { get }
    /// The readable parts of the stored event `id` (its content decrypted when its decryption is stored), `nil` when
    /// the store does not hold it; a store that cannot be read throws, so the arrival is derived again later, never
    /// taken for "not this kind" and passed for good.
    func event(_ id: EventId) async throws(ToolError) -> ArrivalEventParts?
    /// The direct chat with `person` alone that the account has joined (`DirectRooms.existing`, joined only), `nil`
    /// for none: the channel's sender gate for messages (8.7); a store that cannot be read throws.
    func joinedDirectChat(with person: UserId) async throws(ToolError) -> RoomId?
    /// The routing servers of links to messages of `room` (`MessageLinkServers`, the window's Copy Link's); none when
    /// the store cannot be read, so a link still names the room and the message.
    func linkServers(of room: RoomId) async -> [ServerName]
}

extension DerivationReads {
    /// No stored event: reads that derive from the journal row alone.
    package func event(_ id: EventId) async throws(ToolError) -> ArrivalEventParts? {
        nil
    }

    /// No direct chat: reads that know none push no message.
    package func joinedDirectChat(with person: UserId) async throws(ToolError) -> RoomId? {
        nil
    }

    /// No servers: reads that know none link through the room alone.
    package func linkServers(of room: RoomId) async -> [ServerName] {
        []
    }
}

/// A Fabric-written channel line (agent access 8.7, 4.9): one fixed sentence per kind naming only the user's own
/// account, written as an interpolated literal in the kind's file (`"Fabric: an invitation for \(account)."`). Only an
/// `OwnIdentifier` interpolates, so a stranger's user ID or server name, a room or event ID, an alias, a labelled
/// identifier or any text does not compile into `content` (AA-T20).
package struct ChannelLine: Sendable, Hashable, ExpressibleByStringInterpolation {
    /// The sentence.
    package let content: String

    /// A line with no account.
    package init(stringLiteral value: StaticString) {
        content = value.description
    }

    /// A line naming the user's own account.
    package init(stringInterpolation: Interpolation) {
        content = stringInterpolation.text
    }

    /// Fabric's line counting the pushes a channel's throttle folded into the next one (8.7): the count is Fabric's
    /// own number, the only value besides the user's own identifiers a line holds.
    package static func folded(_ count: Int) -> ChannelLine {
        ChannelLine(
            counted: count == 1
                ? "Fabric: 1 more event arrived since the last push; the cursor in this push reads it too."
                : "Fabric: \(count) more events arrived since the last push; the cursor in this push reads them too.")
    }

    /// A line of Fabric's own words and numbers.
    private init(counted text: String) {
        content = text
    }

    /// Builds a line from static literals and the user's own identifiers only.
    package struct Interpolation: StringInterpolationProtocol {
        /// Literal pieces are static strings, written in the kind's file.
        package typealias StringLiteralType = StaticString

        /// The text so far.
        fileprivate var text = ""

        /// An empty line of the expected size.
        package init(literalCapacity: Int, interpolationCount: Int) {
            text.reserveCapacity(literalCapacity)
        }

        /// A literal piece.
        package mutating func appendLiteral(_ literal: StaticString) {
            text += literal.description
        }

        /// The user's own account or server.
        package mutating func appendInterpolation(_ identifier: OwnIdentifier) {
            text += identifier.text
        }

    }
}

/// The labelled attributes of a channel push (agent access 8.7, 4.9): fixed keys Claude Code draws as attributes, each
/// identifier a `CheckedIdentifier` or left out, so no space, quote or newline a server or a person chose can break an
/// attribute, and the sealed cursor Fabric made.
package struct ChannelMeta: Sendable, Hashable {
    /// The attributes in key order.
    package let attributes: [ChannelAttribute]

    /// The attributes of one push: the kind, the account, the conversation, the sender, the event and the cursor; an
    /// identifier that does not pass the strict grammar (an alias, a historical user ID with punctuation, a room or
    /// event ID with a newline) is left out.
    package init(kind: EventKindName, account: UserId, conversation: RoomId?, sender: UserId?, event: EventId?, cursor: String?) {
        let identifiers: [(key: String, text: String?)] = [
            ("account", account.rawValue), ("conversation", conversation?.rawValue), ("sender", sender?.rawValue), ("event", event?.rawValue),
        ]
        var attributes = [ChannelAttribute(key: "kind", value: kind.rawValue)]
        for identifier in identifiers {
            if let text = identifier.text, let checked = CheckedIdentifier(text) {
                attributes.append(ChannelAttribute(key: identifier.key, value: checked.text))
            }
        }
        if let cursor {
            attributes.append(ChannelAttribute(key: "cursor", value: cursor))
        }
        self.attributes = attributes
    }
}

/// One attribute of a channel push.
package struct ChannelAttribute: Sendable, Hashable {
    /// A fixed key (`kind`, `account`, `conversation`, `sender`, `event`, `cursor`).
    package let key: String
    /// Its value.
    package let value: String

    /// An attribute.
    package init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// One derived event before the common fields are added: the payload as JSON, what it changes and how it folds.
struct DerivedPayload: Sendable {
    /// The payload.
    let payload: JSONValue
    /// The resources it changes.
    let touches: [ResourceURI]
    /// Whether it changes the conversation list.
    let changesConversationList: Bool
    /// How it folds with events of the same key, or that it never folds.
    let fold: PayloadFold?
    /// Its channel line when its kind pushes it (8.7), `nil` otherwise.
    let channel: ChannelLine?
}

/// A derived payload's fold (agent access 8.3): its key and its payload rebuilt for a count, encoded.
struct PayloadFold: Sendable {
    /// The key.
    let key: EventFoldKey
    /// The payload of `count` folded events.
    let counted: @Sendable (Int) -> JSONValue
}

/// An event kind erased once, when the catalog is built (agent access 8.3, 5.8).
package struct AnyEventKind: Sendable {
    /// The name.
    package let name: EventKindName
    /// The summary.
    package let summary: String
    /// The kind it refines.
    package let refines: EventKindName?
    /// Its arrival filter.
    package let arrivals: ArrivalFilter
    /// The payload's schema.
    package let payloadSchema: JSONValue
    /// The derivation, the payload encoded.
    private let derivation: @Sendable (JournalArrival, any DerivationReads, UserId) async throws(ToolError) -> DerivedPayload?

    /// The erasure of `Kind`.
    package init<Kind: AccessEventKind>(_ kind: Kind.Type) {
        name = Kind.name
        summary = Kind.summary.description
        refines = Kind.refines
        arrivals = Kind.arrivals
        payloadSchema = Kind.Payload.schema.value
        derivation = { arrival, reads, account throws(ToolError) in
            guard let payload = try await Kind.derive(arrival, reads) else {
                return nil
            }
            let fold: PayloadFold?
            switch Kind.folding {
            case .never:
                fold = nil
            case .byKey(let key, let counted):
                fold = PayloadFold(key: key(payload), counted: { count in Kind.Payload.shape.encode(counted(payload, count)) })
            }
            let own = CheckedIdentifier(account.rawValue).flatMap { OwnIdentifier($0, among: OwnAccounts([account])) }
            return DerivedPayload(
                payload: Kind.Payload.shape.encode(payload), touches: Kind.touches(payload, arrival: arrival, account: account),
                changesConversationList: Kind.changesConversationList, fold: fold,
                channel: await Kind.channelLine(payload, arrival: arrival, account: own, reads: reads))
        }
    }

    /// The payload of `arrival` for `account`'s user, or `nil` when the arrival is not this kind or the filter does
    /// not match it.
    func derive(_ arrival: JournalArrival, reads: any DerivationReads, account: UserId) async throws(ToolError) -> DerivedPayload? {
        guard arrivals.matches(arrival) else {
            return nil
        }
        return try await derivation(arrival, reads, account)
    }
}
