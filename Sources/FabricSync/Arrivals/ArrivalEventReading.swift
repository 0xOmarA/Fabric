package import FabricCore
internal import FabricE2EE
package import FabricJSON
internal import FabricProtocol
internal import FabricRichText
package import FabricStore

/// What agent access reads of a journal row's event beyond the row (agent access 8.2, 8.3): its readable type and
/// content, decrypted when it is encrypted and its decryption is stored (`DecryptedPayloadReader`, which never
/// decrypts), the content it replaced (`unsigned.prev_content`) for a state event, its relation, a message's export
/// text, and whether it is the `m.room.encryption` that turned encryption on in its room as the store recorded it. A message decrypted from a device its owner has not cross-signed (`SenderDeviceTrust`) keeps its type and
/// `msgtype` but no content or text, so no event built from it carries a preview (owner decision 16, answer 5). The
/// journal's reader computes the closed discriminators from it, and the event kinds derive their payloads from it, so a
/// kind reads no SQL.
///
/// ```swift
/// let parts = try ArrivalEventReading.event(id, account: account, in: snapshot)
/// ```
package enum ArrivalEventReading {
    /// The stored event `id`'s readable parts in `account`'s store, `nil` when the store does not hold it.
    package static func event(_ id: EventId, account: AccountKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ArrivalEventParts? {
        guard case .interned(let reference) = try snapshot.lookup(id), let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first else {
            return nil
        }
        let outer = try? JSONDocument.parse(stored.raw).root
        let outerContent = outer?["content"]
        let relation = try? outerContent?["m.relates_to"]?.decode(String.self, at: "rel_type")
        let stateKey = try? outer?.decode(String.self, at: "state_key")
        let previous = (outer?["unsigned"]?["prev_content"]).flatMap { try? $0.value() }
        var type = stored.type
        var content: JSONView? = outerContent
        var decryption = ArrivalDecryption.clear
        if stored.type == "m.room.encrypted" {
            switch try DecryptedPayloadReader().read(reference.nid, in: snapshot) {
            case .decrypted(let decrypted):
                if let contents = try? decrypted.payload.contents() {
                    type = contents.type.rawValue
                    content = try? contents.content.document().root
                    decryption = .decrypted
                    if case .interned(let sender) = try snapshot.identifier(of: stored.sender),
                        try SenderDeviceTrust.read(account: account, in: snapshot).unverifiedDevice(of: decrypted, sentBy: sender, in: snapshot)
                    {
                        decryption = .unverifiedDevice
                    }
                } else {
                    content = nil
                    decryption = .failed
                }
            case .undecryptable:
                content = nil
                decryption = .failed
            case .noRecord:
                content = nil
                decryption = .pending
            }
        }
        var text: UserText?
        var msgtype: String?
        if type == "m.room.message", let content, let message = try? RoomMessageContent(json: content) {
            let shown = message.newContent.flatMap { try? RoomMessageContent(json: JSONDocument.parse(Array($0.encoded())).root) } ?? message
            text = PlainProjection.text(of: RichContent.document(for: shown), for: .export, names: NoMentionNames())
            msgtype = message.kind.msgtype
        }
        if decryption == .unverifiedDevice {
            text = nil
            content = nil
        }
        let replyTo = try? outerContent?["m.relates_to"]?["m.in_reply_to"]?.decode(EventId.self, at: "event_id")
        let threadRoot = relation == "m.thread" ? try? outerContent?["m.relates_to"]?.decode(EventId.self, at: "event_id") : nil
        var clear = ClearArrivalMark.unmarked
        if decryption == .clear, stored.redaction == .none {
            let replaced = relation == "m.replace" ? try? outerContent?["m.relates_to"]?.decode(EventId.self, at: "event_id") : nil
            let related = try ClearArrival.relation(to: replaced ?? replyTo, in: snapshot)
            if try ClearArrival.room(stored.room, in: snapshot)
                .marks(reference.nid, type: stored.type, stateKey: stateKey == nil ? .absent : .present, relation: related, in: snapshot)
            {
                clear = .notEncrypted
            }
        }
        var turnsEncryptionOn = false
        if stored.type == StateTypes.encryption, stateKey == "" {
            turnsEncryptionOn = try settingsEvent(of: stored.room, in: snapshot) == reference.nid
        }
        return ArrivalEventParts(
            type: type, stateKey: stateKey, content: content.flatMap { try? $0.value() }, previousContent: previous, relation: relation, msgtype: msgtype,
            text: text, replyTo: replyTo, threadRoot: threadRoot, decryption: decryption, clear: clear, redacted: stored.redaction != .none,
            turnsEncryptionOn: turnsEncryptionOn)
    }

    /// The event the room's sticky encryption state took its settings from (`room_encryption.settings_event_nid`, DC
    /// 9.4): the first valid `m.room.encryption` the store saw, from any source, which moved the room to `encrypted`
    /// and is never replaced; `nil` while the room is not encrypted.
    private static func settingsEvent(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EventNid? {
        guard case .encrypted(let settings, _) = try RoomEncryptionStore.encryption(of: room, in: snapshot) else {
            return nil
        }
        return settings.event
    }
}

/// A journal row's event as `ArrivalEventReading` read it.
package struct ArrivalEventParts: Sendable, Hashable {
    /// The readable type: the inner type of a decrypted event.
    package let type: String
    /// The state key, for a state event.
    package let stateKey: String?
    /// The readable content, absent while it cannot be decrypted or when it came from an unverified device.
    package let content: JSONValue?
    /// The content a state event replaced.
    package let previousContent: JSONValue?
    /// `m.relates_to.rel_type`.
    package let relation: String?
    /// A message's `msgtype`.
    package let msgtype: String?
    /// A message's export text, its edit's new content for an edit; absent for one from an unverified device.
    package let text: UserText?
    /// The message it replies to.
    package let replyTo: EventId?
    /// The thread it belongs to.
    package let threadRoot: EventId?
    /// Whether and how it was decrypted.
    package let decryption: ArrivalDecryption
    /// Whether it arrived in clear in a conversation this Mac knows to be encrypted (`ClearArrival`).
    package let clear: ClearArrivalMark
    /// Whether the store holds its redacted form.
    package let redacted: Bool
    /// Whether it is the `m.room.encryption` (state key `""`) that turned encryption on in its room: the event the
    /// room's sticky encryption state took its settings from (DC 9.4, `room_encryption.settings_event_nid`). Read from
    /// the store, never from `unsigned.prev_content`, which a server may leave out (DC 9.1; tuwunel strips it from a
    /// sync's state section, and the store keeps the first copy of an event it received), so an `m.room.encryption`
    /// sent again in a room already encrypted, or after its first one was redacted, never reads as turning it on.
    package let turnsEncryptionOn: Bool

    /// Parts from their values.
    package init(
        type: String, stateKey: String?, content: JSONValue?, previousContent: JSONValue?, relation: String?, msgtype: String?, text: UserText?,
        replyTo: EventId?, threadRoot: EventId?, decryption: ArrivalDecryption, clear: ClearArrivalMark, redacted: Bool,
        turnsEncryptionOn: Bool = false
    ) {
        self.type = type
        self.stateKey = stateKey
        self.content = content
        self.previousContent = previousContent
        self.relation = relation
        self.msgtype = msgtype
        self.text = text
        self.replyTo = replyTo
        self.threadRoot = threadRoot
        self.decryption = decryption
        self.clear = clear
        self.redacted = redacted
        self.turnsEncryptionOn = turnsEncryptionOn
    }

    /// A string member of the content.
    package func contentText(_ member: String) -> String? {
        guard case .object(let object)? = content, case .string(let text)? = object[JSONKey(member)] else {
            return nil
        }
        return text
    }

    /// A string member of the previous content.
    package func previousText(_ member: String) -> String? {
        guard case .object(let object)? = previousContent, case .string(let text)? = object[JSONKey(member)] else {
            return nil
        }
        return text
    }
}

/// Whether an arrival's event was encrypted and how far it decrypted.
package enum ArrivalDecryption: Sendable, Hashable {
    /// It was not encrypted.
    case clear
    /// It decrypted.
    case decrypted
    /// It decrypted from a device its owner has not cross-signed: its text is never shown.
    case unverifiedDevice
    /// Its key has not arrived.
    case pending
    /// It cannot be decrypted.
    case failed
}
