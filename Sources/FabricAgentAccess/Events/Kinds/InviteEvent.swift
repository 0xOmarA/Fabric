package import FabricCore
package import FabricMCP
internal import FabricSync

/// `invite` (agent access 8.3): the user's own membership became an invitation. An invitation is known from its
/// stripped state, so the journal row has no stored event; a row with one counts when the event's membership is
/// `invite`. `new_direct_chat` refines it for a first contact's direct invitation.
package enum InviteEvent: AccessEventKind {
    /// The payload.
    package struct Payload: ToolOutput {
        /// Who sent it.
        package let inviter: UserId?
        /// Whether it is an invitation to a direct chat.
        package let isDirect: Bool

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(inviter:isDirect:), Field("inviter", \.inviter, doc: "Who invited the user."),
            Field("is_direct", \.isDirect, doc: "Whether it is an invitation to a direct chat."))
    }

    /// `invite`.
    package static let name: EventKindName = "invite"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "An invitation to a conversation; answer it with respond_to_invite."
    /// It refines nothing.
    package static let refines: EventKindName? = nil
    /// The user's own membership becoming an invitation (its own profile changes are `display_name_changed`'s, its own
    /// leave, kick or ban `membership_changed`'s).
    package static let arrivals = ArrivalFilter.ownMembership(.memberChange([.invitation]))
    /// An invitation adds to the conversation list.
    package static let changesConversationList = true

    /// The invitation, or `nil` for another change of the user's own membership.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard try await isInvitation(arrival, reads) else {
            return nil
        }
        return Payload(inviter: arrival.sender, isDirect: arrival.flags.contains(.direct) || arrival.flags.contains(.firstContact))
    }

    /// Whether `arrival` made the user's membership an invitation.
    static func isInvitation(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Bool {
        guard let event = arrival.event else {
            return true
        }
        return try await reads.event(event)?.contentText("membership") == "invite"
    }

    /// An invitation changes the account's conversation list.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        ConversationResource.touched(by: arrival, account: account)
    }

    /// Pushed on a channel (8.7) as the fixed sentence of 8.7, carrying nothing the inviter chose: a stranger can invite
    /// at will.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        guard let account else {
            return "Fabric: an invitation for your account."
        }
        return "Fabric: an invitation for \(account)."
    }
}
