package import FabricCore
internal import FabricJSON
internal import FabricPresentation
internal import FabricRichText
package import FabricStore
package import FabricSync
internal import FabricUI
internal import FabricWork
package import Foundation
internal import os

/// Forward… on a message row (DESIGN.md 3.8.5): the conversations a copy may go to, and the copy's send.
///
/// The chooser lists every joined conversation that is not a space where the account may send the message's type on
/// the wire (`RoomCapabilities.send`: `m.room.encrypted` in an encrypted destination, `m.room.message` otherwise); one
/// whose answer is not known yet is listed, since the copy goes through the send queue like any message and a refusal
/// shows as Not Delivered there [S12]. Matrix has no forwarding relation, so the copy is a new `m.room.message` with the
/// message's content as the user sees it: the decrypted payload of an encrypted message, the latest edit's
/// `m.new_content` of an edited one, without the original's `m.relates_to` (a reply, a thread or an edit belongs to the
/// original conversation) and with an empty `m.mentions`, so the copy notifies nobody (`mentions.md`); a legacy reply
/// fallback goes with the reply it quoted (`ReplyFallback`). Whether the message is a reply is read from the stored
/// event's cleartext `m.relates_to`, as the timeline reads it: an encrypted event's payload never holds one (EI S7), so an
/// encrypted reply's quote of its parent never reaches a conversation the parent was not in. It is sent through the
/// account's send path, which encrypts it for an encrypted destination (EI 1.17).
///
/// ```swift
/// let forwarding = MessageForwarding(user: me, readers: surface.readers, sends: surface.sends)
/// let choices = await forwarding.destinations(locale: locale)
/// _ = await forwarding.forward(event, to: choices[0].room)
/// ```
nonisolated package struct MessageForwarding: Sendable {
    /// The account's user.
    private let user: UserId
    /// The account's readers.
    private let readers: ReaderPool
    /// The account's send path.
    private let sends: SendSubmitter

    /// The forwarding of the account of `user`, read through `readers` and sent through `sends`.
    package init(user: UserId, readers: ReaderPool, sends: SendSubmitter) {
        self.user = user
        self.readers = readers
        self.sends = sends
    }

    /// The conversations a forwarded message may go to, by name (see the type's documentation); none when the store
    /// cannot be read.
    package func destinations(locale: Locale) async -> [ConversationChoice] {
        guard let type = Self.messageType else {
            return []
        }
        let facts = RoomFacts(account: user)
        do {
            let named = try await readers.read { snapshot throws(StoreFailure) -> [(RoomId, RoomDisplayName?)] in
                var found: [(RoomId, RoomDisplayName?)] = []
                for room in try ConversationMenuReads.joinedRooms(in: snapshot) {
                    let name: RoomDisplayName?
                    switch try RoomSummaryRead.summary(of: room, in: snapshot) {
                    case .summarised(let summary) where summary.kind == .space: continue
                    case .summarised(let summary): name = summary.displayName
                    case .notSummarised: name = nil
                    }
                    if case .denied = try facts.capabilities(of: room, in: snapshot).send(type) {
                        continue
                    }
                    found.append((room, name))
                }
                return found
            }.value
            return named.map { room, name in
                ConversationChoice(room: room, name: name.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? room.rawValue)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            Log.ui.error("the conversations to forward to could not be read: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    /// Sends a copy of `event`'s content to `destination` (see the type's documentation).
    package func forward(_ event: EventId, to destination: RoomId) async -> ForwardOutcome {
        let content: JSONObject?
        do {
            content = try await readers.read { snapshot throws(StoreFailure) in try Self.forwardedContent(of: event, in: snapshot) }.value
        } catch {
            Log.ui.error("a forwarded message could not be read: \(String(describing: error), privacy: .public)")
            return .failed
        }
        guard let content, let type = Self.messageType else {
            return .notForwardable
        }
        let send = SendRoomEventCommand(room: destination, transaction: .generate(), eventType: type, content: content, kind: .message, target: .none)
        do {
            _ = try await sends.submit(send, origin: .ui)
            return .sent
        } catch {
            Log.ui.error("a forwarded message could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed
        }
    }

    /// `m.room.message`, the one type Forward… sends; nil only if the identifier rules ever refused the name.
    static let messageType = try? EventType("m.room.message")

    /// The content a copy of `event` carries, read in `snapshot`; nil when the store does not hold the event, it is not
    /// an `m.room.message` (or not decrypted yet), or it was removed.
    static func forwardedContent(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONObject? {
        guard case .interned(let reference) = try snapshot.lookup(event), let original = try readable(reference.nid, in: snapshot),
            original.type == "m.room.message"
        else {
            return nil
        }
        var shown = original.content
        if case .computed(let effective) = try RelationsRead.effectiveContent(of: event, in: snapshot), case .edited(let editing) = effective.edit,
            case .interned(let edit) = try snapshot.lookup(editing), let replacement = try readable(edit.nid, in: snapshot),
            case .object(let newContent) = replacement.content["m.new_content"]
        {
            shown = newContent
        }
        return copy(of: shown, replying: original.relation.flatMap(Self.inReplyTo) != nil)
    }

    /// `content` as a copy sends it: without its relation, its edit's new content and its mentions, with an empty
    /// `m.mentions`, and without a legacy reply fallback when the original replied; nil when it has no text to show
    /// (a removed message keeps neither `msgtype` nor `body`).
    static func copy(of content: JSONObject, replying: Bool) -> JSONObject? {
        guard case .string = content["msgtype"], case .string(let body) = content["body"] else {
            return nil
        }
        var copy = JSONObject(members: content.members.filter { !Self.originalOnly.contains($0.key) })
        if replying {
            copy["body"] = .string(ReplyFallback.strip(body: body))
            if case .string(let formatted) = content["formatted_body"] {
                copy["formatted_body"] = .string(Self.strippingReplyElement(formatted))
            }
        }
        copy["m.mentions"] = .object(JSONObject())
        return copy
    }

    /// The keys that belong to the original event only.
    private static let originalOnly: Set<JSONKey> = ["m.relates_to", "m.new_content", "m.mentions"]

    /// `html` without a leading `<mx-reply>` element, the HTML half of a legacy reply fallback.
    private static func strippingReplyElement(_ html: String) -> String {
        guard html.hasPrefix("<mx-reply>"), let end = html.range(of: "</mx-reply>") else {
            return html
        }
        return String(html[end.upperBound...])
    }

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
        guard let raw = try snapshot.query(EventSourceQuery.byEvent, Parameters(nid)).first, let root = try? JSONDocument.parse(raw).root,
            let type = try? root.decode(String.self, at: "type"), case .object(let clear)? = try? root["content"]?.value()
        else {
            return nil
        }
        guard type == "m.room.encrypted" else {
            return ReadableEvent(type: type, content: clear, relation: clear["m.relates_to"])
        }
        guard case .decrypted(let payload) = try DecryptedRelationPlaintext().plaintext(of: nid, in: snapshot),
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
    /// The conversation.
    package let room: RoomId
    /// Its name as the room list shows it.
    package let name: String

    /// A choice from its parts.
    package init(room: RoomId, name: String) {
        self.room = room
        self.name = name
    }
}

/// How a forward ended.
nonisolated package enum ForwardOutcome: Sendable, Equatable {
    /// The copy is in the destination's send queue.
    case sent
    /// The message cannot be forwarded: it is not stored, not a message, not decrypted yet, or removed.
    case notForwardable
    /// The store could not be read or the send could not be recorded.
    case failed
}
