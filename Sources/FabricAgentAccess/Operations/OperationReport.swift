package import FabricJSON
package import FabricMCP
package import FabricStore
internal import Foundation

/// What every command tool returns, and what `get_operation` and `cancel_operation` return (agent access 6.3): the
/// operation's handle and state, and its outcome once it succeeded, its failure once it failed, or why it waits. A
/// state other than `succeeded` is a normal answer with the handle; the model checks it later with `get_operation`.
package struct OperationReport<Outcome: SchemaValue>: ToolOutput {
    /// `op_` and 22 base64url characters, bound to the client in the command's origin (4.8); absent only when nothing
    /// needed doing (`alreadyDone`).
    package let operation: OperationHandle?
    /// The tool that started it, which also tells `get_operation`'s reader which outcome shape it holds.
    package let tool: ToolName
    /// Where the operation is.
    package let state: OperationState
    /// True when the requested state already held and nothing was submitted.
    package let alreadyDone: Bool?
    /// What a succeeded operation made, rebuilt from committed data by the tool's `outcome(of:)`.
    package let outcome: Outcome?
    /// The mapped reason and Fabric's sentence, when it failed (10.3).
    package let failure: OperationFailure?
    /// Why it waits: a registered wait reason, an open set of snake_case codes.
    package let waiting: OperationCode?
    /// True when the wait is on the user in Fabric (4.7); the model should tell the user.
    package let needsYouInFabric: Bool?
    /// `done` of `total` units for long work.
    package let progress: OperationProgress?
    /// Where the user's approval stands, for an operation Fabric asked the user about (4.7).
    package let approval: ApprovalReport?

    /// A report from its parts; the framework builds reports (`OperationReports`), tools never do.
    package init(
        operation: OperationHandle?, tool: ToolName, state: OperationState, alreadyDone: Bool?, outcome: Outcome?, failure: OperationFailure?,
        waiting: OperationCode?, needsYouInFabric: Bool?, progress: OperationProgress?, approval: ApprovalReport? = nil
    ) {
        self.operation = operation
        self.tool = tool
        self.state = state
        self.alreadyDone = alreadyDone
        self.outcome = outcome
        self.failure = failure
        self.waiting = waiting
        self.needsYouInFabric = needsYouInFabric
        self.progress = progress
        self.approval = approval
    }

    /// This report with `approval`.
    func with(approval: ApprovalReport) -> OperationReport {
        OperationReport(
            operation: operation, tool: tool, state: state, alreadyDone: alreadyDone, outcome: outcome, failure: failure, waiting: waiting,
            needsYouInFabric: needsYouInFabric, progress: progress, approval: approval)
    }

    /// The fields, in the order of 6.3.
    package static var shape: ObjectShape<OperationReport> {
        ObjectShape(
            OperationReport.init(operation:tool:state:alreadyDone:outcome:failure:waiting:needsYouInFabric:progress:approval:),
            Field("operation", \.operation, doc: "The operation's handle; pass it to get_operation or cancel_operation."),
            Field("tool", \.tool, doc: "The tool that started the operation."),
            Field("state", \.state, doc: "queued, running, waiting, succeeded, failed or cancelled."),
            Field("already_done", \.alreadyDone, doc: "True when the requested state already held, so nothing was sent."),
            Field("outcome", \.outcome, doc: "What the operation made, once it succeeded."),
            Field("failure", \.failure, doc: "Why the operation failed."),
            Field(
                "waiting", \.waiting,
                doc: "Why the operation waits: for_owner, for_network, for_you_in_fabric, held (a send that waited over an hour without a connection, which goes only if the person chooses Send Now in Fabric), for_sign_in, rate_limited_by_server, or another reason Fabric names."
            ),
            Field("needs_you_in_fabric", \.needsYouInFabric, doc: "True when the user must answer in Fabric; tell them."),
            Field("progress", \.progress, doc: "How far long work got."),
            Field("approval", \.approval, doc: "Where the user's approval stands, when Fabric asked the user first."))
    }
}

/// Where an operation is (agent access 6.3).
package enum OperationState: String, SchemaEnum, Hashable {
    /// In the inbox, not imported yet.
    case queued
    /// Imported and running.
    case running
    /// Waiting for something, the user included.
    case waiting
    /// Done.
    case succeeded
    /// Failed; `failure` says why.
    case failed
    /// Withdrawn before import, or cancelled.
    case cancelled
}

/// An operation's handle (agent access 4.8): `op_` and the base64url of its `CommandID`. The handle is not sealed:
/// possession is never authorisation, because an operation is answered only for the client its command's origin
/// names, read from the inbox, the import tombstone or the intent.
package struct OperationHandle: SchemaValue, Hashable {
    /// The prefix.
    private static let prefix = "op_"

    /// The operation's command.
    package let command: CommandID

    /// The handle of `command`.
    package init(_ command: CommandID) {
        self.command = command
    }

    /// `string` with the handle's pattern.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "pattern": "^op_[A-Za-z0-9_-]{22}$", "description": "An operation handle Fabric gave this client."])
    }

    /// The handle's text.
    package var text: String {
        Self.prefix + Base64URL.encode(Data(command.bytes))
    }

    /// Reads a handle; anything that is not `op_` and 16 bytes of base64url is `operation_not_found`, never a schema
    /// fault naming the value.
    package init(text: String) throws(ToolError) {
        guard text.hasPrefix(Self.prefix), let bytes = try? Base64URL.decode(String(text.dropFirst(Self.prefix.count))),
            let command = try? CommandID(bytes: Array(bytes))
        else {
            throw .operationNotFound
        }
        self.command = command
    }

    /// Decodes a string of the handle's pattern.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard let handle = try? OperationHandle(text: text) else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        self = handle
    }

    /// The handle's text.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// A snake_case code from an open set (a wait reason, an operation failure code), so a kind that registers a new one
/// changes no tool's output schema (6.3). Built only from Fabric's registrations and constants.
package struct OperationCode: SchemaValue, Hashable {
    /// The code.
    package let rawValue: String

    /// A code from a registration or a Fabric constant.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// `string`, snake_case.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "pattern": "^[a-z][a-z0-9_]*$"])
    }

    /// Decodes a snake_case string (the kit reads outputs back).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard FieldName.isValid(text) else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        rawValue = text
    }

    /// The code.
    package func schemaJSON() -> JSONValue {
        .string(rawValue)
    }
}

/// A sentence Fabric wrote (an operation failure's message): a registered constant or a template filled with the user's
/// own identifiers, numbers and facts only (10.2). Outputs only.
package struct FabricSentence: SchemaValue, Hashable {
    /// The text.
    package let text: String

    /// A sentence from Fabric's registrations and text table.
    package init(_ text: String) {
        self.text = text
    }

    /// `string`.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "description": "Fabric's own sentence."])
    }

    /// Decodes a string (the kit reads outputs back).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        self.text = text
    }

    /// The text.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// Why an operation failed (agent access 6.3, 10.3): the mapped code, whether a retry may succeed, Fabric's sentence,
/// and the server's error code when the server refused it.
package struct OperationFailure: ToolOutput, Hashable {
    /// The code: a `ToolError` code, a shared terminal reason's or a kind's registered reason's.
    package let code: OperationCode
    /// Whether the same request may succeed later.
    package let retryable: Bool
    /// Fabric's sentence.
    package let message: FabricSentence
    /// The server's error code for `server_refused` (`M_FORBIDDEN`), a labelled value: a code the specification
    /// defines, or one it does not that passed the code grammar (`RefusalCode`), never in `message` then.
    package let errcode: ServerErrorCode?

    /// A failure from its parts.
    package init(code: OperationCode, retryable: Bool, message: FabricSentence, errcode: ServerErrorCode?) {
        self.code = code
        self.retryable = retryable
        self.message = message
        self.errcode = errcode
    }

    /// The fields.
    package static let shape = ObjectShape(
        OperationFailure.init(code:retryable:message:errcode:),
        Field("code", \.code, doc: "The reason's code."),
        Field("retryable", \.retryable, doc: "Whether the same request may succeed later."),
        Field("message", \.message, doc: "Fabric's sentence about the failure."),
        Field("errcode", \.errcode, doc: "The server's error code, when the server refused the request."))
}

/// How far long work got.
package struct OperationProgress: ToolOutput, Hashable {
    /// Units done.
    package let done: Int64
    /// Units in all.
    package let total: Int64

    /// Progress from its parts.
    package init(done: Int64, total: Int64) {
        self.done = done
        self.total = total
    }

    /// The fields.
    package static let shape = ObjectShape(
        OperationProgress.init(done:total:), Field("done", \.done, doc: "Units done."), Field("total", \.total, doc: "Units in all."))
}

/// A tool's wire name in a result: `string` with the name grammar.
extension ToolName: SchemaValue {
    /// `string` with the name grammar.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "pattern": "^[a-z][a-z0-9_]{2,47}$"])
    }

    /// Decodes a name of the grammar.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        let name = ToolName(wire: text)
        guard name.isValid else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        self = name
    }

    /// The name.
    package func schemaJSON() -> JSONValue {
        .string(rawValue)
    }
}
