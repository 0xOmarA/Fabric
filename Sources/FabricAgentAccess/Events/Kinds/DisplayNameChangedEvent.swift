package import FabricCore
package import FabricMCP
internal import FabricSync

/// `display_name_changed` (agent access 8.3): an `m.room.member` whose display name changed while its membership stayed
/// `join`, the user's own profile change included, folded within one result: one person's change to one new name seen in
/// many conversations is one event whose `conversations_affected` counts the conversations the client may see. The
/// user's own change is their own event, told only with `include_my_own`.
package enum DisplayNameChangedEvent: AccessEventKind {
    /// The payload.
    package struct Payload: ToolOutput {
        /// Whose name changed.
        package let person: UserId
        /// The name before.
        package let oldName: UntrustedText?
        /// The new name, absent when it was removed.
        package let newName: UntrustedText?
        /// In how many conversations this result saw the change.
        package let conversationsAffected: Int64

        /// The shape.
        package static let shape = ObjectShape(
            Payload.init(person:oldName:newName:conversationsAffected:), Field("person", \.person, doc: "Whose display name changed."),
            Field("old_name", \.oldName, doc: "The name before."), Field("new_name", \.newName, doc: "The new name; absent when it was removed."),
            Field("conversations_affected", \.conversationsAffected, doc: "In how many of your conversations the change was seen."))
    }

    /// `display_name_changed`.
    package static let name: EventKindName = "display_name_changed"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "Someone changed their display name."
    /// It refines nothing.
    package static let refines: EventKindName? = nil
    /// Member events whose display name changed, the user's own among them (their own profile change, 8.3), which the
    /// journal records as own membership rows.
    package static let arrivals = ArrivalFilter(
        sources: [.roomEvent, .settle, .ownMembership], types: ["m.room.member"], discriminator: .memberChange([.displayName]))
    /// A rename may rename direct chats.
    package static let changesConversationList = false
    /// One person's change to one name folds into one event.
    package static let folding = EventFolding<Payload>.byKey(
        key: { payload in EventFoldKey(payload.person.rawValue, payload.newName.map { "named:" + $0.foldKey } ?? "removed") },
        counted: { payload, count in
            Payload(person: payload.person, oldName: payload.oldName, newName: payload.newName, conversationsAffected: Int64(count))
        })

    /// The person and the names, from the stored event.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard let event = arrival.event, let parts = try await reads.event(event), let person = parts.stateKey.flatMap({ try? UserId($0) }) else {
            return nil
        }
        return Payload(
            person: person, oldName: UntrustedText.nonEmpty(parts.previousText("displayname").map(UserText.init)),
            newName: UntrustedText.nonEmpty(parts.contentText("displayname").map(UserText.init)), conversationsAffected: 1)
    }

    /// The user's own rename changes their profile; another person's changes no resource the client reads directly.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        guard payload.person == account else {
            return []
        }
        return [ResourceURI(canonical: "fabric://account/\(URITemplate.percentEncode(account.rawValue))/profile")]
    }

    /// Never pushed on a channel in this version.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}
