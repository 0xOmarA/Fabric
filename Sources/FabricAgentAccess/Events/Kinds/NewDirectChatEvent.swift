package import FabricCore
package import FabricMCP
internal import FabricSync

/// `new_direct_chat` (agent access 8.3), refining `invite`: an invitation marked direct from a person the user has no
/// direct chat with (`first_contact`), so waiting for `invite` also returns it.
package enum NewDirectChatEvent: AccessEventKind {
    /// The payload.
    package struct Payload: ToolOutput {
        /// Who sent it.
        package let inviter: UserId?
        /// Always true.
        package let isDirect: Bool

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(inviter:isDirect:), Field("inviter", \.inviter, doc: "Who invited the user."),
            Field("is_direct", \.isDirect, doc: "true: an invitation to a direct chat."))
    }

    /// `new_direct_chat`.
    package static let name: EventKindName = "new_direct_chat"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "Someone the user has no direct chat with started one."
    /// It refines `invite`.
    package static let refines: EventKindName? = InviteEvent.name
    /// The arrivals of `invite`.
    package static let arrivals = InviteEvent.arrivals
    /// A new chat adds to the conversation list.
    package static let changesConversationList = true

    /// The invitation when it is a first contact's direct one.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard arrival.flags.contains(.firstContact), try await InviteEvent.isInvitation(arrival, reads) else {
            return nil
        }
        return Payload(inviter: arrival.sender, isDirect: true)
    }

    /// A new chat changes the account's conversation list.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        ConversationResource.touched(by: arrival, account: account)
    }

    /// Pushed on a channel (8.7) as the fixed sentence of 8.7, carrying nothing the stranger chose.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        guard let account else {
            return "Fabric: someone new wants to chat with your account."
        }
        return "Fabric: someone new wants to chat with \(account)."
    }
}
