package import FabricCore
package import FabricMCP

/// `messages_missing`, the framework's event kind (agent access 8.3): a gap row (8.2) says messages in a conversation
/// may be missing until Fabric fills the gap. Every filter that includes a kind built from room events includes it,
/// whatever `kinds` lists, so a model waiting on a muted room learns at once that it should call `read_messages` rather
/// than mistaking a gap for silence. Its payload is the conversation; it is never pushed on a channel.
package enum MessagesMissingEvent: AccessEventKind {
    /// The payload: the conversation whose messages may be missing.
    package struct Payload: ToolOutput {
        /// The conversation.
        package let conversation: RoomId

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(conversation:), Field("conversation", \.conversation, doc: "The conversation whose messages may be missing."))
    }

    /// `messages_missing`.
    package static let name: EventKindName = "messages_missing"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "Messages in a conversation may be missing until Fabric fills a gap; read them with read_messages."
    /// It refines nothing.
    package static let refines: EventKindName? = nil
    /// Gap rows.
    package static let arrivals = ArrivalFilter.gap
    /// It never changes the conversation list.
    package static let changesConversationList = false

    /// The conversation of a gap row; a gap whose room the journal no longer resolves is not an event.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        arrival.room.map(Payload.init(conversation:))
    }

    /// A gap changes no resource until it is filled, which places the messages as their own arrivals.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed on a channel.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}
