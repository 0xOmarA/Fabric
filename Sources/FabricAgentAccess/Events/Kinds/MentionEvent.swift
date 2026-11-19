package import FabricCore
package import FabricMCP
internal import FabricSync

/// `mention` (agent access 8.3), refining `message`: a message the ledger's push evaluation highlights for the user
/// (`mentions_me`), at placement or on its settle row, so waiting for `message` also returns mentions and a mention that
/// decrypts later comes back as a mention.
package enum MentionEvent: AccessEventKind {
    /// The payload: the message and how it mentions the user.
    package struct Payload: ToolOutput {
        /// The message.
        package let message: ArrivedMessage
        /// How it mentions the user.
        package let mentionKind: MentionKindValue

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(message:mentionKind:), Field("message", \.message, doc: "The message."),
            Field("mention_kind", \.mentionKind, doc: "user when it mentions the user by name, the only kind this version reports."))
    }

    /// `mention`.
    package static let name: EventKindName = "mention"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "A message that mentions the user."
    /// It refines `message`.
    package static let refines: EventKindName? = MessageEvent.name
    /// The arrivals of `message`.
    package static let arrivals = MessageEvent.arrivals
    /// A mention reorders the conversation list.
    package static let changesConversationList = true

    /// The message when the ledger highlights it for the user.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard arrival.flags.contains(.mentionsMe), let message = try await ArrivedMessage.derive(arrival, reads) else {
            return nil
        }
        return Payload(message: message, mentionKind: .user)
    }

    /// A mention changes its conversation.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        ConversationResource.touched(by: arrival, account: account)
    }

    /// Pushed on a channel (8.7), as one fixed sentence naming only the user's own account.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        guard let account else {
            return "Fabric: someone mentioned your account. Call wait_for_events with the cursor in this push, or read_messages with the conversation in it."
        }
        return "Fabric: someone mentioned \(account). Call wait_for_events with the cursor in this push, or read_messages with the conversation in it."
    }
}

/// How a message mentions the user.
package enum MentionKindValue: String, SchemaEnumValue {
    /// By the user's ID or name.
    case user
    /// The whole room.
    case room
    /// A keyword the user chose.
    case keyword
}
