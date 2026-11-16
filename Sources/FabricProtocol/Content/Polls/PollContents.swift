internal import FabricCore
package import FabricJSON

/// Which spelling of the poll events a content uses.
///
/// Polls are not in the checked-in spec snapshot; they follow MSC3381. Clients still send the unstable
/// spelling (`org.matrix.msc3381.poll.*`, text under `org.matrix.msc1767.text`) next to the stable one
/// (`m.poll.*`, text under `m.text`), so a content remembers its spelling and re-encodes in it.
package enum PollNaming: Sendable, Hashable {
    /// The `m.poll.*` spelling.
    case stable
    /// The `org.matrix.msc3381.poll.*` spelling.
    case unstable

    /// The key of the poll object of a start event.
    package var startKey: JSONKey {
        switch self {
        case .stable: "m.poll"
        case .unstable: "org.matrix.msc3381.poll.start"
        }
    }

    /// The key of the response object of an unstable response event.
    package var responseKey: JSONKey {
        switch self {
        case .stable: "m.poll.response"
        case .unstable: "org.matrix.msc3381.poll.response"
        }
    }

    /// The key of the marker object of an end event.
    package var endKey: JSONKey {
        switch self {
        case .stable: "m.poll.end"
        case .unstable: "org.matrix.msc3381.poll.end"
        }
    }

    /// The key of an answer's ID.
    package var answerIdKey: JSONKey {
        switch self {
        case .stable: "m.id"
        case .unstable: "id"
        }
    }

    /// The key of text.
    package var textKey: JSONKey {
        switch self {
        case .stable: "m.text"
        case .unstable: "org.matrix.msc1767.text"
        }
    }
}

/// A text that an extensible event writes as a plain string, a list of MIME-typed blocks, or an object that
/// holds either under a text key.
package struct ExtensibleText: JSONCodable, Sendable, Hashable {
    /// The text as received.
    package let value: JSONValue

    /// A text from its JSON form.
    package init(value: JSONValue) {
        self.value = value
    }

    /// A plain-string text.
    package init(plain: String) {
        value = .string(plain)
    }

    /// Decodes a string, a list or an object; any other JSON kind fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string, .array, .object:
            value = try json.value()
        case .null, .boolean, .number:
            throw JSONDecodingError(.typeMismatch(expected: .string, found: json.kind))
        }
    }

    /// Encodes the text as received.
    package func jsonValue() -> JSONValue {
        value
    }

    /// The plain-text rendering: the string, the first `text/plain` block (or the first block without a
    /// type), or the text an object holds under `m.text`, `org.matrix.msc1767.text` or `body`; `nil` when
    /// the text has none.
    package var plainText: String? {
        switch value {
        case .string(let text):
            return text
        case .array(let blocks):
            return blocks.compactMap(Self.plainBody).first
        case .object(let object):
            return ["m.text", "org.matrix.msc1767.text", "body"]
                .compactMap { object[JSONKey($0)] }
                .compactMap { ExtensibleText(value: $0).plainText }
                .first
        case .null, .bool, .number:
            return nil
        }
    }

    /// The body of a block that is plain text or has no type.
    private static func plainBody(of block: JSONValue) -> String? {
        guard case .object(let object) = block, case .string(let body)? = object["body"] else {
            return nil
        }
        switch object["mimetype"] {
        case nil, .string("text/plain")?: return body
        case .some: return nil
        }
    }
}

/// The content of a poll start event: `m.poll.start` or `org.matrix.msc3381.poll.start`.
package struct PollStartContent: JSONCodable, Sendable, Hashable {
    /// The spelling the content uses.
    package var naming: PollNaming
    /// The poll itself.
    package var poll: PollDefinition
    /// The text shown by clients that do not know polls.
    package var fallbackText: ExtensibleText?
    /// `m.mentions`, when given and well formed.
    package var mentions: MentionsContent?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A poll start.
    package init(
        naming: PollNaming, poll: PollDefinition, fallbackText: ExtensibleText? = nil,
        mentions: MentionsContent? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.naming = naming
        self.poll = poll
        self.fallbackText = fallbackText
        self.mentions = mentions
        self.extensions = extensions
    }

    /// Decodes a poll start from whichever spelling it uses; a content with neither poll object fails.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        naming = fields.member(PollNaming.stable.startKey) != nil ? .stable : .unstable
        poll = try fields.required(naming.startKey, as: PollDefinition.self)
        fallbackText = fields.lenient(naming.textKey, as: ExtensibleText.self)
        mentions = fields.lenient("m.mentions", as: MentionsContent.self)
        extensions = try fields.extensions()
    }

    /// Encodes the poll start.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write(naming.startKey, poll)
        writer.writeIfPresent(naming.textKey, fallbackText)
        writer.writeIfPresent("m.mentions", mentions)
        return writer.finish(extensions: extensions)
    }
}

/// The poll object of a start event: kind, limit, question and answers.
package struct PollDefinition: JSONCodable, Sendable, Hashable {
    /// The `kind` as received, in either spelling; `pollKind` interprets it.
    package var kind: String?
    /// How many answers a voter may select; one when absent.
    package var maxSelections: Int64?
    /// The question.
    package var question: ExtensibleText
    /// The answers a voter chooses from.
    package var answers: [PollAnswer]
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A poll.
    package init(
        kind: String? = nil, maxSelections: Int64? = nil, question: ExtensibleText, answers: [PollAnswer],
        extensions: JSONObject = JSONObject()
    ) {
        self.kind = kind
        self.maxSelections = maxSelections
        self.question = question
        self.answers = answers
        self.extensions = extensions
    }

    /// Decodes a poll; `question` and `answers` are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        kind = fields.lenient("kind", as: String.self)
        maxSelections = fields.lenient("max_selections", as: Int64.self).map(WireNumber.count)
        question = try fields.required("question", as: ExtensibleText.self)
        answers = try fields.required("answers", as: [PollAnswer].self)
        extensions = try fields.extensions()
    }

    /// Encodes the poll.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("kind", kind)
        writer.writeIfPresent("max_selections", maxSelections)
        writer.write("question", question)
        writer.write("answers", answers)
        return writer.finish(extensions: extensions)
    }

    /// Whether results are shown while voting is open, from either spelling of the kind.
    package var pollKind: PollKind? {
        kind.map { PollKind(spellingTolerant: $0) }
    }
}

/// One answer of a poll.
package struct PollAnswer: JSONCodable, Sendable, Hashable {
    /// The spelling the answer's keys use: `m.id` and `m.text`, or `id` and `org.matrix.msc1767.text`.
    package var naming: PollNaming
    /// The ID a response selects the answer by.
    package var id: String
    /// The answer text.
    package var text: ExtensibleText
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An answer.
    package init(naming: PollNaming, id: String, text: ExtensibleText, extensions: JSONObject = JSONObject()) {
        self.naming = naming
        self.id = id
        self.text = text
        self.extensions = extensions
    }

    /// Decodes an answer in either spelling; the ID and the text are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        naming = fields.member("m.id") != nil ? .stable : .unstable
        id = try fields.required(naming.answerIdKey, as: String.self)
        text = try fields.required(naming.textKey, as: ExtensibleText.self)
        extensions = try fields.extensions()
    }

    /// Encodes the answer in its spelling.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write(naming.answerIdKey, id)
        writer.write(naming.textKey, text)
        return writer.finish(extensions: extensions)
    }
}

/// A poll kind, read from either spelling of its wire value.
package enum PollKind: Sendable, Hashable {
    /// Results are visible while voting is open.
    case disclosed
    /// Results are hidden until the poll ends.
    case undisclosed
    /// A kind a later spec adds.
    case unknown(String)

    /// The case for a wire value of either spelling.
    package init(spellingTolerant value: String) {
        switch value {
        case "m.disclosed", "m.poll.disclosed", "org.matrix.msc3381.poll.disclosed": self = .disclosed
        case "m.undisclosed", "m.poll.undisclosed", "org.matrix.msc3381.poll.undisclosed": self = .undisclosed
        default: self = .unknown(value)
        }
    }
}

/// The content of a poll response event: `m.poll.response` or `org.matrix.msc3381.poll.response`.
package struct PollResponseContent: JSONCodable, Sendable, Hashable {
    /// The spelling the content uses.
    package var naming: PollNaming
    /// The relation to the poll start, `m.reference` to its event.
    package var relatesTo: RelatesToContent?
    /// The IDs of the selected answers.
    package var selections: [String]
    /// Members of the unstable response object other than `answers`, kept verbatim.
    package var responseExtensions: JSONObject
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A response.
    package init(
        naming: PollNaming, relatesTo: RelatesToContent?, selections: [String],
        responseExtensions: JSONObject = JSONObject(), extensions: JSONObject = JSONObject()
    ) {
        self.naming = naming
        self.relatesTo = relatesTo
        self.selections = selections
        self.responseExtensions = responseExtensions
        self.extensions = extensions
    }

    /// Decodes a response: `m.selections` for the stable spelling, `answers` inside the response object for
    /// the unstable one.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        relatesTo = fields.lenient("m.relates_to", as: RelatesToContent.self)
        if let object = fields.member(PollNaming.unstable.responseKey), object.kind == .object {
            var inner = try ContentFields(object)
            naming = .unstable
            selections = try inner.required("answers", as: [String].self)
            responseExtensions = try inner.extensions()
            fields.take(PollNaming.unstable.responseKey)
        } else {
            naming = .stable
            selections = try fields.required("m.selections", as: [String].self)
            responseExtensions = JSONObject()
        }
        extensions = try fields.extensions()
    }

    /// Encodes the response.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("m.relates_to", relatesTo)
        switch naming {
        case .stable:
            writer.write("m.selections", selections)
        case .unstable:
            var inner = ContentWriter()
            inner.write("answers", selections)
            writer.write(naming.responseKey, inner.finish(extensions: responseExtensions))
        }
        return writer.finish(extensions: extensions)
    }
}

/// The content of a poll end event: `m.poll.end` or `org.matrix.msc3381.poll.end`.
package struct PollEndContent: JSONCodable, Sendable, Hashable {
    /// The spelling the content uses.
    package var naming: PollNaming
    /// The relation to the poll start, `m.reference` to its event.
    package var relatesTo: RelatesToContent?
    /// The text shown by clients that do not know polls.
    package var fallbackText: ExtensibleText?
    /// The marker object, kept as received.
    package var marker: JSONValue
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An end event.
    package init(
        naming: PollNaming, relatesTo: RelatesToContent?, fallbackText: ExtensibleText? = nil,
        marker: JSONValue = .object(JSONObject()), extensions: JSONObject = JSONObject()
    ) {
        self.naming = naming
        self.relatesTo = relatesTo
        self.fallbackText = fallbackText
        self.marker = marker
        self.extensions = extensions
    }

    /// Decodes an end event; the marker object of either spelling is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        relatesTo = fields.lenient("m.relates_to", as: RelatesToContent.self)
        naming = fields.member(PollNaming.stable.endKey) != nil ? .stable : .unstable
        marker = try fields.required(naming.endKey, as: JSONValue.self)
        fallbackText = fields.lenient(naming.textKey, as: ExtensibleText.self)
        extensions = try fields.extensions()
    }

    /// Encodes the end event.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("m.relates_to", relatesTo)
        writer.write(naming.endKey, marker)
        writer.writeIfPresent(naming.textKey, fallbackText)
        return writer.finish(extensions: extensions)
    }
}
