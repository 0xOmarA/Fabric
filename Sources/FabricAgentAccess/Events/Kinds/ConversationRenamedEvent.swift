package import FabricCore
package import FabricMCP
internal import FabricSync

/// `conversation_renamed` (agent access 8.3): an `m.room.name` placed in a joined conversation, with the name it
/// replaced when the stored event carries it.
package enum ConversationRenamedEvent: AccessEventKind {
    /// The payload.
    package struct Payload: ToolOutput {
        /// The name before.
        package let oldName: UntrustedText?
        /// The new name, absent when the name was removed.
        package let newName: UntrustedText?

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(oldName:newName:), Field("old_name", \.oldName, doc: "The name before."),
            Field("new_name", \.newName, doc: "The new name; absent when the name was removed."))
    }

    /// `conversation_renamed`.
    package static let name: EventKindName = "conversation_renamed"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "A conversation was renamed."
    /// It refines nothing.
    package static let refines: EventKindName? = nil
    /// Room name events.
    package static let arrivals = ArrivalFilter.roomEvent(["m.room.name"])
    /// A rename changes the conversation list.
    package static let changesConversationList = true

    /// The names, from the stored event.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard let event = arrival.event, let parts = try await reads.event(event) else {
            return nil
        }
        return Payload(
            oldName: UntrustedText.nonEmpty(parts.previousText("name").map(UserText.init)),
            newName: UntrustedText.nonEmpty(parts.contentText("name").map(UserText.init)))
    }

    /// A rename changes its conversation.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        ConversationResource.touched(by: arrival, account: account)
    }

    /// Never pushed on a channel in this version.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}
