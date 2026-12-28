package import FabricComponents
package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricPresentation
internal import FabricRichText
package import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI
package import FabricWork
package import Foundation
internal import os

/// Forward… on a message row (DESIGN.md 3.8.5): the conversations a copy may go to, and the copy's send.
///
/// The chooser lists the conversations `ForwardDestinations` names: every joined conversation that is not a space where
/// the account may send the message's type on the wire, one whose answer is not known yet included. Matrix has no forwarding relation, so the copy is a new `m.room.message` with the
/// message's content as the user sees it: the decrypted payload of an encrypted message, the latest edit's
/// `m.new_content` of an edited one, without the original's `m.relates_to` (a reply, a thread or an edit belongs to the
/// original conversation) and with an empty `m.mentions`, so the copy notifies nobody (`mentions.md`); a legacy reply
/// fallback goes with the reply it quoted (`ReplyFallback`). Whether the message is a reply is read as the timeline reads
/// it (`EventClassifier`, `SearchClassifier`): from the stored event's cleartext `m.relates_to`, since an encrypted
/// event's payload never holds one (EI S7), and never for an edit's `m.new_content`, which is shown as a message that
/// replies to nothing. Every `mx-reply` element leaves the formatted body whatever the relation, as the timeline's
/// sanitiser removes it, so a quote the user never saw (perhaps from an encrypted conversation) never reaches the
/// destination. It is sent through the account's send path, which encrypts it for an encrypted destination (EI 1.17).
///
/// ```swift
/// let forwarding = MessageForwarding(user: me, readers: surface.readers, sends: surface.sends)
/// let choices = try await forwarding.destinations(locale: locale)
/// _ = await forwarding.forward(event, revision: preview.revision, to: choices[0].room)
/// ```
nonisolated package struct MessageForwarding: Sendable {
    private let user: UserId
    private let readers: ReaderPool
    /// The account's send path.
    private let sends: SendSubmitter

    /// The forwarding of the account of `user`, read through `readers` and sent through `sends`.
    package init(user: UserId, readers: ReaderPool, sends: SendSubmitter) {
        self.user = user
        self.readers = readers
        self.sends = sends
    }

    /// The conversations a forwarded message may go to, by name (`ForwardDestinations.rooms`, the rule the menu's Forward…
    /// follows); a store that cannot be read throws why, as `forward(_:to:)` reports it, so the press says so rather than
    /// reading as a chooser with nothing to offer.
    package func destinations(locale: Locale) async throws(CommandSubmitFailure) -> [ConversationChoice] {
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                let rooms = try ForwardDestinations.rooms(of: user, in: snapshot)
                let facts = RoomFacts(account: user)
                var choices: [ConversationChoice] = []
                for (room, summary) in rooms {
                    // The visible sidebar may be filtered, paged, or showing a different space.
                    // Name and identify every destination from the same snapshot as its permissions.
                    let face: ConversationFace
                    if let summary {
                        face = try ConversationFaces.face(of: room, own: user, summary: summary, in: snapshot)
                    } else {
                        face = .room
                    }
                    let title: RoomTitle
                    if face == .person(user) {
                        title = .plain(try OwnConversation.name(of: user, in: room, snapshot: snapshot))
                    } else if let summary {
                        title = RoomTitle(summary.displayName, locale: locale)
                    } else {
                        title = .sentence(.unnamed)
                    }
                    var choice = ConversationChoice(room: room, name: RoomListText.title(title, locale: locale))
                    if let peer = face.person {
                        choice.face = .person(peer, photo: try RoomSummaryRead.memberAvatar(of: peer, in: room, snapshot: snapshot))
                        choice.own = peer == user
                    } else {
                        choice.face = .room(RoomAccessGlyph(joinRule: try facts.joinRule(of: room, in: snapshot)))
                        choice.addresses = try facts.publishedAddresses(of: room, in: snapshot)
                    }
                    choices.append(choice)
                }
                let groups = Dictionary(grouping: choices, by: \.name)
                for index in choices.indices {
                    let choice = choices[index]
                    guard let group = groups[choice.name], group.count > 1 else { continue }
                    if let person = choice.person {
                        if group.count(where: { $0.person == person }) == 1 { continue }
                        choices[index].addresses = try facts.publishedAddresses(of: choice.room, in: snapshot)
                    } else if let alias = choice.addresses.first, group.count(where: { $0.addresses.contains(alias) }) == 1 {
                        continue
                    }
                    if case .content(let view) = try facts.state("m.room.topic", of: choice.room, in: snapshot) {
                        choices[index].topic = try? view.decode(String.self, at: JSONKey("topic"))
                    }
                    choices[index].members = try facts.members(of: choice.room, in: snapshot).members.count { $0.membership == .join }
                }
                return choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }.value
        } catch {
            Log.ui.error("the conversations to forward to could not be read: \(cases: error)")
            throw CommandSubmitFailure(error)
        }
    }

    func preview(_ event: EventId, room: RoomId, own: OwnDevice, formatter: TimeFormatter) async throws(CommandSubmitFailure) -> ForwardMessagePreview? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                try ForwardMessagePreview.read(event, room: room, own: own, formatter: formatter, in: snapshot)
            }.value
        } catch {
            throw CommandSubmitFailure(error)
        }
    }

    /// Sends a copy of `event`'s content to `destination` (see the type's documentation), after `comment`, formatted as
    /// the composer sends it, as a message of its own when one was written, as Slack sends a forward's comment.
    package func forward(_ event: EventId, revision: EventId, to destination: RoomId, comment: FirstMessage? = nil) async -> ForwardOutcome {
        let checked: (revision: EventId?, content: JSONObject?)
        do {
            // A change can win the race with a click or an explicit retry.
            // Check the reviewed version before submitting even the comment.
            checked = try await readers.read { snapshot throws(StoreFailure) -> (EventId?, JSONObject?) in
                let current = try ForwardMessagePreview.revision(of: event, in: snapshot)
                guard current == revision else { return (current, nil) }
                return (current, try Self.forwardedContent(of: event, revision: revision, in: snapshot))
            }.value
        } catch {
            Log.ui.error("a forwarded message could not be read: \(cases: error)")
            return .failed(CommandSubmitFailure(error))
        }
        guard checked.revision == revision else { return .changed }
        guard let content = checked.content, let type = ForwardDestinations.messageType else {
            return .notForwardable
        }
        if let comment {
            do {
                _ = try await sends.submit(
                    SendRoomEventCommand(room: destination, transaction: comment.transaction, eventType: type, content: comment.content, kind: .message, target: .none),
                    origin: .ui)
            } catch {
                Log.ui.error("a forward's comment could not be recorded: \(cases: error)")
                return .failed(error)
            }
        }
        let send = SendRoomEventCommand(room: destination, transaction: .generate(), eventType: type, content: content, kind: .message, target: .none)
        do {
            _ = try await sends.submit(send, origin: .ui)
            return .sent
        } catch {
            Log.ui.error("a forwarded message could not be recorded: \(cases: error)")
            return .failed(error)
        }
    }

    /// The content a copy of `event` carries, read in `snapshot`; nil when the store does not hold the event, it is not
    /// an `m.room.message` (or not decrypted yet), or it was removed.
    private static func forwardedContent(of event: EventId, revision: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONObject? {
        guard case .interned(let reference) = try snapshot.lookup(event), let original = try readable(reference.nid, in: snapshot),
            original.type == "m.room.message", case .string = original.content["body"]
        else {
            return nil
        }
        var edit: JSONObject?
        if revision != event {
            guard case .interned(let stored) = try snapshot.lookup(revision), let replacement = try readable(stored.nid, in: snapshot),
                case .object(let newContent) = replacement.content["m.new_content"]
            else { return nil }
            edit = newContent
        }
        return copy(of: original.content, relation: original.relation, edit: edit)
    }

    /// The copy of a message whose content is `content` and whose cleartext relation is `relation`, shown as `edit` (the
    /// latest edit's `m.new_content`) when it was edited: the timeline shows an edit's new content as a message that
    /// replies to nothing (`EventClassifier`, `SearchClassifier`), so it keeps a leading quote of its own, while the
    /// unedited reply loses its fallback.
    static func copy(of content: JSONObject, relation: JSONValue?, edit: JSONObject?) -> JSONObject? {
        if let edit {
            return copy(of: edit, replying: false)
        }
        return copy(of: content, replying: relation.flatMap(Self.inReplyTo) != nil)
    }

    /// `content` as a copy sends it: without its relation, its edit's new content and its mentions, with an empty
    /// `m.mentions`, and without a legacy reply fallback; nil when it has no text to show (a removed message keeps neither
    /// `msgtype` nor `body`).
    ///
    /// The HTML loses every `mx-reply` element whatever `replying` says (`ReplyFallback.strip(html:)`), and is dropped with
    /// its `format` when nothing else was in it. The body loses its leading `> ` lines when the message is a reply, or
    /// when its HTML held an `mx-reply` and keeps something else, the quote those lines repeat; a message that replies to
    /// nothing otherwise keeps a leading quote of its own, as its row shows it.
    static func copy(of content: JSONObject, replying: Bool) -> JSONObject? {
        guard case .string = content["msgtype"], case .string(let body) = content["body"] else {
            return nil
        }
        var copy = JSONObject(members: content.members.filter { !Self.originalOnly.contains($0.key) })
        var quoted = replying
        if content["format"] == .string("org.matrix.custom.html"), case .string(let formatted) = content["formatted_body"] {
            switch ReplyFallback.strip(html: formatted) {
            case .unchanged:
                break
            case .stripped(let html?):
                copy["formatted_body"] = .string(html)
                quoted = true
            case .stripped(nil):
                copy["formatted_body"] = nil
                copy["format"] = nil
            }
        }
        if quoted {
            copy["body"] = .string(ReplyFallback.strip(body: body))
        }
        copy["m.mentions"] = .object(JSONObject())
        return copy
    }

    /// The keys that belong to the original event only.
    private static let originalOnly: Set<JSONKey> = ["m.relates_to", "m.new_content", "m.mentions"]

    /// The event a relation's `m.in_reply_to` names.
    private static func inReplyTo(_ relation: JSONValue) -> String? {
        guard case .object(let object) = relation, case .object(let reply) = object["m.in_reply_to"], case .string(let event) = reply["event_id"] else {
            return nil
        }
        return event
    }

    /// The type and content of the stored event `nid` as its user sees it: the clear envelope's, or an encrypted one's
    /// decrypted payload, with the envelope's relation; nil while an encrypted event is not decrypted or the stored bytes
    /// do not read.
    private static func readable(_ nid: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ReadableEvent? {
        guard let raw = try snapshot.query(eventSourceQuery, Parameters(nid)).first, let root = try? JSONDocument.parse(raw).root,
            let type = try? root.decode(String.self, at: "type"), case .object(let clear)? = try? root["content"]?.value()
        else {
            return nil
        }
        guard type == "m.room.encrypted" else {
            return ReadableEvent(type: type, content: clear, relation: clear["m.relates_to"])
        }
        guard let payload = try DecryptedPayloadReader().plaintext(of: nid, in: snapshot).payload,
            case .object(let content)? = try? payload.content.document().root.value()
        else {
            return nil
        }
        return ReadableEvent(type: payload.type, content: content, relation: clear["m.relates_to"])
    }
}

/// One stored event's type and content as its user sees it, and the relation it carries.
nonisolated private struct ReadableEvent {
    /// The type: the payload's for an encrypted event.
    let type: String
    /// The content: the payload's for an encrypted event, which never holds an `m.relates_to`.
    let content: JSONObject
    /// The `m.relates_to` of the envelope's clear content, when it has one: an encrypted event's relation is its
    /// cleartext copy, since EI removes the payload's (spec "Forming relationships between events", EI S7).
    let relation: JSONValue?
}

/// One conversation the Forward… chooser offers.
nonisolated package struct ConversationChoice: Sendable, Equatable {
    package let room: RoomId
    /// Its name as the room list shows it.
    package let name: String

    /// The addresses this room publishes, main address first.
    package var addresses: [RoomAlias]
    /// The conversation's topic, read when another conversation shares its name.
    package var topic: String?
    /// How many people have joined it, read when another conversation shares its name.
    package var members: Int?
    /// What leads its row in Forward…'s search: the person's avatar, or the room's # or lock, as the sidebar shows it.
    package var face: ForwardRecipient.Face = .room(.open)
    var person: UserId? {
        if case .person(let user, _) = face { return user }
        return nil
    }
    /// Whether it is the account's conversation with itself, listed first as "Name (you)".
    package var own = false
    /// The presence dot after its name.
    package var presence: PresenceMark?

    package init(room: RoomId, name: String, alias: RoomAlias? = nil, topic: String? = nil, members: Int? = nil) {
        self.room = room
        self.name = name
        addresses = alias.map { [$0] } ?? []
        self.topic = topic
        self.members = members
    }

    /// The longest topic shown to tell two conversations apart, in characters.
    static let summaryCharacters = 40
    /// How many of a room ID's last characters tell two conversations apart when nothing a person reads does.
    static let idTail = 6

    /// Keep the Matrix ID through search, selection and confirmation. If two conversations
    /// lead to the same account, distinguish those rooms as well.
    package static func display(_ choices: [Self]) -> [AppKitPromptChoice] {
        let names = Dictionary(grouping: choices, by: \.name)
        return choices.map { choice in
            let group = names[choice.name] ?? []
            let identity: String?
            if let person = choice.person, !choice.own {
                let matches = group.filter { $0.person == person }
                if matches.count > 1 {
                    identity = person.rawValue + " · " + Self.identity(of: choice, among: matches)
                } else {
                    identity = choice.name == person.rawValue ? nil : person.rawValue
                }
            } else {
                identity = group.count > 1 ? Self.identity(of: choice, among: group) : nil
            }
            return AppKitPromptChoice(title: choice.name, identity: identity)
        }
    }

    /// What tells `choice` apart from the others of `group`, which share its name.
    static func identity(of choice: Self, among group: [Self]) -> String {
        if let alias = choice.addresses.first, group.count(where: { $0.addresses.contains(alias) }) == 1 {
            return alias.rawValue
        }
        if let topic = shortTopic(choice.topic), group.filter({ shortTopic($0.topic) == topic }).count == 1 {
            return topic
        }
        if let members = choice.members, group.filter({ $0.members == members }).count == 1 {
            return L10n.headerMemberCount(count: members)
        }
        let local = choice.room.rawValue.dropFirst().prefix { $0 != ":" }
        return local.count <= idTail ? String(local) : "…" + local.suffix(idTail)
    }

    /// The topic's first line, cut at a word to `summaryCharacters` characters with an ellipsis; nil when empty.
    static func shortTopic(_ topic: String?) -> String? {
        guard let line = topic?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces), !line.isEmpty else {
            return nil
        }
        guard line.count > summaryCharacters else {
            return line
        }
        let cut = line.prefix(summaryCharacters)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// How a forward ended.
nonisolated package enum ForwardOutcome: Sendable, Equatable {
    /// The copy is in the destination's send queue.
    case sent
    /// A newer version has not been reviewed.
    case changed
    /// The message cannot be forwarded: it is not stored, not a message, not decrypted yet, or removed.
    case notForwardable
    /// The store could not be read, or the send could not be recorded, for this reason; nothing was sent.
    case failed(CommandSubmitFailure)
}
