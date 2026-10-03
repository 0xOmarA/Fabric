package import FabricJSON

/// The content of an `m.room.message` event (spec `instant_messaging.md`, `event_replacements.md`).
///
/// `body` and `msgtype` define the type and are strict. The msgtype-specific fields live in `kind`, which
/// is an open enum: an unknown msgtype decodes as `.unknown` and keeps every other member in
/// `extensions`. The relation, the mentions and the replacement content are lenient, so a malformed one
/// leaves a displayable message rather than an inert one.
///
/// ```swift
/// let content = RoomMessageContent(body: "hello", kind: .text(TextMessage()))
/// ```
package struct RoomMessageContent: JSONCodable, Sendable, Hashable {
    /// The plain-text fallback or caption.
    package var body: String
    /// The msgtype and the fields that belong to it.
    package var kind: MessageKind
    /// `m.relates_to`, when given and well formed.
    package var relatesTo: RelatesToContent?
    /// `m.mentions`, when given and well formed.
    package var mentions: MentionsContent?
    /// `m.new_content` of an edit, as received; `replacementContent()` decodes it.
    package var newContent: JSONValue?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A message.
    package init(
        body: String,
        kind: MessageKind,
        relatesTo: RelatesToContent? = nil,
        mentions: MentionsContent? = nil,
        newContent: JSONValue? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.body = body
        self.kind = kind
        self.relatesTo = relatesTo
        self.mentions = mentions
        self.newContent = newContent
        self.extensions = extensions
    }

    /// Decodes a message; a missing `body` or `msgtype` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        body = try fields.required("body", as: String.self)
        let msgtype = try fields.required("msgtype", as: String.self)
        kind = try MessageKind.read(msgtype: msgtype, from: &fields)
        relatesTo = fields.lenient("m.relates_to", as: RelatesToContent.self)
        mentions = fields.lenient("m.mentions", as: MentionsContent.self)
        newContent = fields.lenient("m.new_content", as: JSONValue.self)
        extensions = try fields.extensions()
    }

    /// Encodes the message.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("msgtype", kind.msgtype)
        writer.write("body", body)
        kind.write(into: &writer)
        writer.writeIfPresent("m.relates_to", relatesTo)
        writer.writeIfPresent("m.mentions", mentions)
        writer.writeIfPresent("m.new_content", newContent)
        return writer.finish(extensions: extensions)
    }

    /// The content an edit replaces the original with, decoded from `m.new_content`.
    ///
    /// `nil` when this message carries no `m.new_content`; a malformed one is `.malformed` with its bytes,
    /// so the edit can be shown as unusable instead of being dropped.
    package func replacementContent() -> Decoded<RoomMessageContent>? {
        guard let newContent else {
            return nil
        }
        do {
            let document = try JSONDocument.parse(newContent.encoded())
            return Decoded<RoomMessageContent>.decode(from: document.root)
        } catch {
            let violation = JSONConstraintViolation(rule: "content.newContent.unreadable")
            return .malformed(RawJSON(bytes: newContent.encoded()), JSONDecodingError(.constraint(violation)))
        }
    }
}
