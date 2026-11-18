package import FabricCore
package import FabricMCP
internal import FabricSync

/// `message` (agent access 8.3): a new message in a conversation, decrypted or still waiting for its key, never the
/// user's own unless the wait asks; a message decrypted later comes back once more from its settle row with `revision:
/// decrypted`. Its payload says what kind of message it is and carries the first 280 characters of its export text,
/// absent while it cannot be decrypted.
package enum MessageEvent: AccessEventKind {
    /// The payload: the message.
    package struct Payload: ToolOutput {
        /// The message.
        package let message: ArrivedMessage

        /// The shape.
        package static let shape = ObjectShape(Payload.init(message:), Field("message", \.message, doc: "The message."))
    }

    /// `message`.
    package static let name: EventKindName = "message"
    /// The `kinds` documentation line.
    package static let summary: StaticString = "A new message in a conversation, with the start of its text."
    /// It refines nothing.
    package static let refines: EventKindName? = nil
    /// Messages, stickers, polls and encrypted events, placed or settled.
    package static let arrivals = ArrivalFilter.roomEvent(ArrivedMessage.types)
    /// A new message reorders the conversation list.
    package static let changesConversationList = true

    /// The message, or `nil` for an encrypted event that is no message.
    package static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        try await ArrivedMessage.derive(arrival, reads).map(Payload.init(message:))
    }

    /// A message changes its conversation.
    package static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        ConversationResource.touched(by: arrival, account: account)
    }

    /// Pushed on a channel only in a direct chat the user joined with the message's sender (8.7: never a stranger's
    /// message in a group room), as one fixed sentence naming only the user's own account.
    package static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        guard let room = arrival.room, let sender = arrival.sender, (try? await reads.joinedDirectChat(with: sender)) == room else {
            return nil
        }
        guard let account else {
            return "Fabric: new message in a direct chat for your account. Call wait_for_events with the cursor in this push, or read_messages with the conversation in it."
        }
        return "Fabric: new message in a direct chat for \(account). Call wait_for_events with the cursor in this push, or read_messages with the conversation in it."
    }
}

/// A message an event carries (agent access 8.3): `{event_id, kind, text_preview?, reply_to?, thread_root?,
/// decryption?, not_encrypted?}`.
package struct ArrivedMessage: ToolOutput, Hashable {
    /// The event.
    package let eventID: EventId
    /// Its kind.
    package let kind: MessageKindValueWire
    /// The first 280 characters of its text.
    package let textPreview: UntrustedText?
    /// The message it replies to.
    package let replyTo: EventId?
    /// Its thread.
    package let threadRoot: EventId?
    /// Why it has no text.
    package let decryption: DecryptionValue?
    /// True when it arrived in clear in an encrypted conversation (`ClearArrival`); absent otherwise.
    package var notEncrypted: Bool? = nil
    /// A matrix.to link to the message, the window's Copy Link's; absent only for an arrival that names no room.
    package var link: PermalinkText? = nil

    /// The event types a message is built from.
    static let types: Set<String> = ["m.room.message", "m.sticker", "m.room.encrypted", "m.poll.start", "org.matrix.msc3381.poll.start"]
    /// The longest preview.
    static let previewCharacters = 280
    /// The cleartext relations of an encrypted event that decrypts to no message: a reaction, and a reference (a poll
    /// response or end, a verification step).
    static let relationsOfNoMessage: Set<String> = ["m.annotation", "m.reference"]

    /// The shape.
    package static let shape = ObjectShape(
        ArrivedMessage.init(eventID:kind:textPreview:replyTo:threadRoot:decryption:notEncrypted:link:), Field("event_id", \.eventID, doc: "The message's event ID."),
        Field("kind", \.kind, doc: "text, emote, notice, image, video, audio, file, location, sticker, poll or unsupported."),
        Field("text_preview", \.textPreview, doc: "The first 280 characters of its text; read the rest with read_messages."),
        Field("reply_to", \.replyTo, doc: "The message it replies to."), Field("thread_root", \.threadRoot, doc: "The thread it belongs to."),
        Field(
            "decryption", \.decryption,
            doc: "pending or failed when it cannot be read yet, unverified_device when it was sent from a device its owner has not verified; it then has no text."),
        Field("not_encrypted", \.notEncrypted, doc: "true when it arrived without encryption in a conversation that is encrypted: This message was sent without encryption."),
        Field("link", \.link, doc: "A matrix.to link to the message, as Fabric's Copy Link writes it; get_message reads it back."))

    /// The message `arrival` is: from the stored event's parts (its decryption as stored), or from the row alone when
    /// the store does not hold the event; `nil` for a redacted event, an encrypted one that decrypted to no message, and
    /// an encrypted reaction or reference (a poll response or end, a verification step) still waiting for its key, which
    /// its cleartext relation names: it would decrypt to no message, so its settle row would derive nothing and a
    /// `message` built from it now would never be resolved. A message from a device its owner has not cross-signed is
    /// `unverified_device` with no preview.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> ArrivedMessage? {
        guard let event = arrival.event else {
            return nil
        }
        var link: PermalinkText?
        if let room = arrival.room {
            link = MessageLink.of(event, in: room, via: await reads.linkServers(of: room))
        }
        guard let parts = try await reads.event(event) else {
            let pending = arrival.flags.contains(.decryptionPending)
            return ArrivedMessage(
                eventID: event, kind: .text, textPreview: nil, replyTo: nil, threadRoot: nil, decryption: pending ? .pending : nil, link: link)
        }
        guard !parts.redacted else {
            return nil
        }
        let decryption: DecryptionValue?
        switch parts.decryption {
        case .pending: decryption = .pending
        case .failed: decryption = .failed
        case .unverifiedDevice: decryption = .unverifiedDevice
        case .clear, .decrypted: decryption = nil
        }
        let kind: MessageKindValueWire
        switch parts.type {
        case "m.room.message": kind = MessageKindValueWire(msgtype: parts.msgtype)
        case "m.sticker": kind = .sticker
        case "m.poll.start", "org.matrix.msc3381.poll.start": kind = .poll
        case "m.room.encrypted" where decryption != nil && !Self.relationsOfNoMessage.contains(parts.relation ?? ""): kind = .text
        default: return nil
        }
        let preview = decryption == nil ? parts.text.map { UntrustedText.cut($0, to: previewCharacters).text } : nil
        return ArrivedMessage(
            eventID: event, kind: kind, textPreview: preview, replyTo: parts.replyTo, threadRoot: parts.threadRoot, decryption: decryption,
            notEncrypted: parts.clear == .notEncrypted ? true : nil, link: link)
    }
}

extension MessageKindValueWire {
    /// The kind of a message's `msgtype`.
    package init(msgtype: String?) {
        switch msgtype {
        case "m.text": self = .text
        case "m.emote": self = .emote
        case "m.notice", "m.server_notice": self = .notice
        case "m.image": self = .image
        case "m.video": self = .video
        case "m.audio": self = .audio
        case "m.file": self = .file
        case "m.location": self = .location
        default: self = .unsupported
        }
    }
}
