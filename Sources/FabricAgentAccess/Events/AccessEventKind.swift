package import FabricCore
package import FabricJSON
internal import FabricMCP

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
    /// Whether it may be pushed on a Claude Code channel, and its Fabric-written line (8.7); `nil` never pushes.
    static func channelLine(_ payload: Payload, account: UserId) -> ChannelLine?
}

/// The store reads a kind's derivation may make (agent access 8.3, 6.0): the account's own store, read-only.
package protocol DerivationReads: Sendable {
    /// The account the arrival belongs to.
    var account: AccountKey { get }
}

/// A Fabric-written channel line (agent access 8.7): one fixed sentence per kind naming only the user's own account.
package struct ChannelLine: Sendable, Hashable {
    /// The sentence.
    package let content: String

    /// A line.
    package init(content: String) {
        self.content = content
    }
}

/// One derived event before the common fields are added: the payload as JSON and what it changes.
struct DerivedPayload: Sendable, Hashable {
    /// The payload.
    let payload: JSONValue
    /// The resources it changes.
    let touches: [ResourceURI]
    /// Whether it changes the conversation list.
    let changesConversationList: Bool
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
            return DerivedPayload(
                payload: Kind.Payload.shape.encode(payload), touches: Kind.touches(payload, arrival: arrival, account: account),
                changesConversationList: Kind.changesConversationList)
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
