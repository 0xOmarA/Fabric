package import FabricJSON
package import FabricMCP

/// Arguments the framework adds to a tool's input by its kind (agent access 5.7, 7.1) and strips before decoding the
/// tool's `Input`, so tool code never sees them: a paged tool's `cursor` and `limit`, a command tool's
/// `client_request_id` and `wait_seconds`. Their fields join the listed input schema.
package protocol FrameworkArguments: SchemaObject {
    /// The member names the framework takes out of the arguments object.
    static var names: Set<String> { get }
}

extension FrameworkArguments {
    /// The names of the shape's fields.
    package static var names: Set<String> {
        Set(shape.fields.map(\.name.rawValue))
    }
}

/// A query tool's: none.
package struct NoFrameworkArguments: FrameworkArguments {
    /// The empty value.
    init() {}

    /// No fields.
    package static let shape = ObjectShape(NoFrameworkArguments.init)
}

/// A paged tool's `cursor` and `limit` (7.1). The listed schema's `limit` carries 1 and the tool's own maximum and
/// default, which the pipeline checks.
package struct PageArguments: FrameworkArguments {
    /// The cursor of the page to read, absent for the first.
    let cursor: CursorArgument?
    /// How many items at most; the tool's default when absent.
    let limit: Int64?

    /// The fields.
    package static let shape = ObjectShape(
        PageArguments.init(cursor:limit:),
        Field("cursor", \.cursor, doc: "The next_cursor of the previous page; leave it out for the first page."),
        Field("limit", \.limit, doc: "How many items at most."))
}

/// A command tool's `client_request_id`, `wait_seconds` and `confirmation` (5.7, 6.3, 4.7).
package struct CommandArguments: FrameworkArguments {
    /// The client's own name for the request.
    let clientRequestID: ClientRequestID?
    /// How long the call waits for the operation to finish, 0 to 30 seconds.
    let waitSeconds: Int64
    /// The token of a `confirmation_required` answer, passed back once the user agreed; stripped before the argument
    /// digest, so a retry with the token and the same `client_request_id` joins the first operation.
    let confirmation: ConfirmationArgument?

    /// The fields.
    package static let shape = ObjectShape(
        CommandArguments.init(clientRequestID:waitSeconds:confirmation:),
        Field(
            "client_request_id", \.clientRequestID,
            doc: "Your own name for this request, 1 to 64 of A-Z, a-z, 0-9, _ . -; pass the same value when you retry, so nothing is done twice."),
        Field(
            "wait_seconds", \.waitSeconds, doc: "How long to wait for the operation to finish before answering with its state, 0 to 30.",
            rule: .range(0...30), default: 10),
        Field(
            "confirmation", \.confirmation,
            doc: "Only after a confirmation_required error: the token it carried, once the user agreed. Leave it out otherwise."))
}

/// A confirmation token as a client sends it back (4.7): a string of at most 4,096 characters, opened (never trusted)
/// by the framework; one that does not open, or opens to another call's, confirms nothing.
package struct ConfirmationArgument: SchemaValue, Hashable {
    /// The text.
    let text: String

    /// `string` of at most 4,096 characters.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "maxLength": 4_096])
    }

    /// Decodes a string of at most 4,096 characters.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard text.unicodeScalars.count <= 4_096 else {
            throw .invalid(JSONPointer.root, .length)
        }
        self.text = text
    }

    /// The text.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// A page cursor as a client sends it: a string of at most 4,096 characters, opened (never trusted) by the framework.
package struct CursorArgument: SchemaValue, Hashable {
    /// The text.
    let text: String

    /// `string` of at most 4,096 characters.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "maxLength": 4_096])
    }

    /// Decodes a string of at most 4,096 characters.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard text.unicodeScalars.count <= 4_096 else {
            throw .invalid(JSONPointer.root, .length)
        }
        self.text = text
    }

    /// The text.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}
