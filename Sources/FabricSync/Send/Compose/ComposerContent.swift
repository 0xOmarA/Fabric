package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricRichText
package import FabricWork
internal import FabricStore

/// Builds the event content of a composer send (ES 1.8.6, 1.7.6; agent access 6.5): FabricRichText's outgoing text
/// without the sender in `m.mentions`, then the relation of the send's placement from `MessageRelation`, the one
/// builder text, media and stickers share. The composer (through the forwarder in FabricPresentation's
/// `ComposerModel.swift`) and agent access's `send_message` and `message_person` both build their sends here, so a
/// message an agent sends is the message the composer would send for the same document.
///
/// ```swift
/// let send = try ComposerContent.command(
///     room: room, own: me, document: document, msgtype: .text, mode: .placed(.reply(to: event, .main)), fallback: .root, names: names)
/// ```
nonisolated package enum ComposerContent {
    /// What a send does: a message placed in the main timeline, a thread or a reply, or an edit of an own message.
    package enum Mode: Sendable, Hashable {
        case placed(MessagePlacement)
        /// An edit of `target`, whose shown revision already mentions `mentions`, so the edit's outer `m.mentions`
        /// lists only the users it adds (spec "Edits of events with mentions").
        case edit(SendTarget, mentions: DocumentMentions)

        package static func edit(_ event: EventId, mentions: DocumentMentions) -> Self {
            .edit(.event(event), mentions: mentions)
        }
    }

    /// The send command of `document` as `msgtype` in `mode`, sent by `own`: no `m.mentions.user_ids` (the message's,
    /// an edit's `m.new_content`'s or an edit's outer one) names `own`, since outgoing messages cannot self-notify
    /// (`mentions.md` 34 to 36). A thread message falls back to `fallback`, the latest event of its thread.
    package static func command(
        room: RoomId, own: UserId, document: RichDocument, msgtype: TextMsgtype, mode: Mode, fallback: ThreadFallbackTarget,
        names: some MentionNameLookup, editingBody: UserText? = nil
    ) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let transaction = TransactionId.generate()
        let eventType = try messageType()
        switch mode {
        case .edit(let target, let previous):
            guard target != .none else {
                throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "edit without a message")))
            }
            let message = content(of: document, msgtype: msgtype, own: own, names: names, editingBody: editingBody)
            let outer = revisionMentions(message.mentions, beyond: previous)
            return SendRoomEventCommand(
                room: room, transaction: transaction, eventType: eventType, content: edit(of: target, replacing: message.content, mentioning: outer),
                kind: .edit, target: target)
        case .placed(let placement):
            let message = content(of: document, msgtype: msgtype, own: own, names: names)
            let relation = placement.relation(fallback: fallback)
            return SendRoomEventCommand(
                room: room, transaction: transaction, eventType: eventType, content: relation.applied(to: object(message.content)),
                target: relation.target, thread: relation.sendThread)
        }
    }

    /// The `m.room.message` content of `document` as `msgtype`, sent by `own`, with no relation: the content a send
    /// built before its room exists carries (a first message of a direct chat, `OpenDMCommand` version 2), which
    /// `command` would build for the same document in the main timeline.
    package static func messageContent(
        of document: RichDocument, msgtype: TextMsgtype, own: UserId, names: some MentionNameLookup
    ) -> JSONObject {
        object(content(of: document, msgtype: msgtype, own: own, names: names).content)
    }

    /// `m.room.message`, which is always a valid event type; a failure would be a broken invariant of this file.
    package static func messageType() throws(CommandSubmitFailure) -> EventType {
        do throws(IdentifierError) {
            return try EventType("m.room.message")
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.message is not a valid event type")))
        }
    }

    /// The message content of `document` and the mentions it makes, without `own`.
    private static func content(of document: RichDocument, msgtype: TextMsgtype, own: UserId, names: some MentionNameLookup, editingBody: UserText? = nil) -> (
        content: JSONValue, mentions: MentionsContent
    ) {
        let outgoing = OutgoingText(draft: document, names: names)
        let text = outgoing.preservingMarkdown(from: editingBody, names: names).sent(by: own)
        return (text.messageContent(msgtype).jsonValue(), text.mentions)
    }

    /// The members of a JSON object value (an empty object for any other value, which `jsonValue()` never returns).
    private static func object(_ value: JSONValue) -> JSONObject {
        if case .object(let object) = value { object } else { JSONObject(members: []) }
    }

    /// The edit content of `target`: the fallback body with `* `, `m.new_content` the new message with the full
    /// mentions of the new version, and the outer `m.mentions` set to `outer`, the mentions due to this revision
    /// (DC 12.7, spec "Event replacements", "Edits of events with mentions"). The outer object is always present, so
    /// receivers never fall back to matching the fallback body.
    private static func edit(of target: SendTarget, replacing message: JSONValue, mentioning outer: MentionsContent) -> JSONObject {
        let new = object(message)
        var fallback = JSONObject(
            members: new.members.map { member -> JSONObject.Member in
                switch (member.key, member.value) {
                case ("body", .string(let body)): JSONObject.Member(key: "body", value: .string("* " + body))
                case ("formatted_body", .string(let body)): JSONObject.Member(key: "formatted_body", value: .string("* " + body))
                default: member
                }
            })
        fallback["m.mentions"] = outer.jsonValue()
        fallback["m.new_content"] = .object(new)
        // RelationFill supplies a pending target's event ID before transmission.
        fallback["m.relates_to"] = ["rel_type": "m.replace"]
        return RelationFill.apply(fallback, target: target)
    }

    /// The mentions due to an edit revision: the users `new` mentions that `previous` (the edited revision's
    /// mentions) does not, in `new`'s order, and `room: true` only when `@room` is newly added; an unchanged set gives
    /// an empty object, so the edit pings no one again.
    private static func revisionMentions(_ new: MentionsContent, beyond previous: DocumentMentions) -> MentionsContent {
        let added = (new.userIds ?? []).filter { !previous.users.contains($0) }
        let room: Bool? =
            switch (new.room, previous.room) {
            case (true?, .absent): true
            case (true?, .present), (false?, _), (nil, _): nil
            }
        return MentionsContent(userIds: added.isEmpty ? nil : added, room: room)
    }
}
