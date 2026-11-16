package import FabricCore
package import FabricMCP
internal import FabricSync

/// `membership_changed` (agent access 8.3): any other `m.room.member` change in a joined conversation (someone joined,
/// left, was invited, removed or banned), with who made it, and the user's own leave, kick or ban, which the journal
/// records as an own membership row.
package enum MembershipChangedEvent: AccessEventKind {
    /// The payload.
    package struct Payload: ToolOutput {
        /// Whose membership changed.
        package let person: UserId
        /// The membership now.
        package let membership: MembershipValue
        /// The membership before.
        package let previousMembership: MembershipValue?
        /// Who made the change.
        package let by: UserId?

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(person:membership:previousMembership:by:), Field("person", \.person, doc: "Whose membership changed."),
            Field("membership", \.membership, doc: "join, leave, invite, ban or knock."),
            Field("previous_membership", \.previousMembership, doc: "The membership before."),
            Field("by", \.by, doc: "Who made the change: the person themself for a join or a leave."))
    }

    /// `membership_changed`.
    package static let name: EventKindName = "membership_changed"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "Someone joined, left, was invited, removed or banned."
    /// It refines nothing.
    package static let refines: EventKindName? = nil
    /// Member events whose membership changed, the user's own among them (an invitation of the user is `invite`'s).
    package static let arrivals = ArrivalFilter(sources: [.roomEvent, .settle, .ownMembership], types: ["m.room.member"], discriminator: .memberChange([.membership]))
    /// Others' membership leaves the conversation list as it is; the user's own leave reaches it through the conversation
    /// list resource every membership change touches.
    package static let changesConversationList = false

    /// The person and the memberships, from the stored event; of the user's own changes only a leave, a kick or a ban.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard let event = arrival.event, let parts = try await reads.event(event), let person = parts.stateKey.flatMap({ try? UserId($0) }),
            let membership = parts.contentText("membership").flatMap(MembershipValue.init(rawValue:))
        else {
            return nil
        }
        if arrival.source == .ownMembership, membership != .leave, membership != .ban {
            return nil
        }
        return Payload(
            person: person, membership: membership, previousMembership: parts.previousText("membership").flatMap(MembershipValue.init(rawValue:)),
            by: arrival.sender)
    }

    /// A membership change changes its conversation.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        ConversationResource.touched(by: arrival, account: account)
    }

    /// Never pushed on a channel in this version.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A membership.
package enum MembershipValue: String, SchemaEnumValue {
    /// Joined.
    case join
    /// Left or removed.
    case leave
    /// Invited.
    case invite
    /// Banned.
    case ban
    /// Asked to join.
    case knock
}
