internal import FabricAPI
internal import FabricCore
internal import FabricRuntime
package import FabricJSON
package import FabricMCP

/// Fabric's sentences for every `ToolError` (agent access 10.2): what happened and what to do next, filled only with
/// the user's own identifiers, numbers and gate facts. The text begins with the code, so the model sees it where a
/// client drops `_meta`. Any other identifier a case carries (the server `server_unreachable` names, which may be one a
/// stranger chose, 4.9) goes into the error object's `ids` under a labelled key, never into the sentence, and so does an
/// error code the specification does not define (`RefusalCode`).
extension ToolError {
    /// The full message: the code, a colon and the sentence.
    package var message: String {
        "\(code): \(sentence)"
    }

    /// The sentence after the code.
    package var sentence: String {
        switch self {
        case .invalidArgument(let fault):
            "The argument at \(fault.path) breaks the rule \(Self.ruleName(fault)). Fix it and call again."
        case .accountRequired(let choices):
            "Name the account to act as: one of \(choices.map(\.user.rawValue).joined(separator: ", "))."
        case .accountNotFound:
            "No account by that ID is available to this client. Call list_accounts for the choices."
        case .accountUnavailable(.locked):
            "Fabric can't read this account's data right now. Opening Fabric usually fixes this."
        case .accountUnavailable(.storageFull):
            "This Mac's disk is full, so Fabric can't save anything for this account. Try again once there is space."
        case .accountUnavailable:
            "Fabric can't use this account right now. Try again later."
        case .conversationNotFound:
            "No conversation by that ID or alias is available. Call list_conversations for the choices."
        case .notInConversation(.joined):
            "The account has not joined this conversation. Join it first."
        case .notInConversation(.invited):
            "The account has no invitation to this conversation."
        case .notInConversation(.left):
            "The account is no longer in this conversation."
        case .notInConversation(.knocked):
            "The account has asked to join this conversation and is not in it yet."
        case .notInConversation(.banned):
            "The account is banned from this conversation."
        case .eventNotFound:
            "No event by that ID is available in this conversation."
        case .personNotFound:
            "No person by that ID was found."
        case .personBlocked:
            "The user ignores this person in Fabric, so Fabric won't contact them for this client."
        case .otherServerNotAllowed:
            "This app has Read Only access, and this would make the user's server contact another server with a value the app chose, which could carry what it read out of this account. Name a conversation the user has already joined, or a person the user shares a conversation with, or search the user's own server."
        case .encryptedConversationsExcluded:
            "This app isn't allowed encrypted conversations, and the chat with this person would be one. Ask the user to allow encrypted conversations in Fabric > Settings > Agents."
        case .noPendingInvite:
            "The account has no pending invitation to this conversation."
        case .operationNotFound:
            "No operation by that handle is available to this client."
        case .notSupported(let fact):
            "The account's server does not allow this (\(fact))."
        case .needsFullAccount(let fact):
            "A guest account can't do this; it needs a full account (\(fact))."
        case .factsUnknown(let fact):
            "Fabric has not yet learned whether this is allowed (\(fact)). Try again in a moment."
        case .notPermittedInConversation(let fact):
            "The account is not permitted to do this in the conversation (\(fact)). Check available_actions with get_conversation."
        case .scopeInsufficient(let scope):
            "This client's access does not cover this (\(scope.rawValue) needed). The user can change it in Fabric's Settings > Agents."
        case .clientNotApproved(let request):
            "Fabric hasn't approved this app yet. Ask the user to review request \(request.text) in Fabric > Settings > Agents, then call this tool again."
        case .clientDenied:
            "The user denied this client access to Fabric."
        case .clientUnidentifiable:
            "Fabric could not identify the program connecting, so it cannot be approved."
        case .rateLimited:
            "Too many calls of this kind. Wait retry_after_seconds and call again."
        case .busy:
            "Fabric is handling too many calls from this client. Wait retry_after_seconds and call again."
        case .tooManyWaits:
            "Too many waits are pending. Let one finish first."
        case .cursorInvalid:
            "The cursor is not one Fabric gave this client. Start again without a cursor."
        case .cursorExpired:
            "The cursor has expired. Start again without a cursor."
        case .waitingForOwner:
            "Fabric is busy with this account right now. Try again in a moment."
        case .serverUnreachable:
            "The server could not be reached. Try again later."
        case .serverRefused(let kind):
            RefusalCode(kind).sentence
        case .requestIdConflict:
            "This client_request_id was already used for a different request. Use a new client_request_id for a new request."
        case .notCancellable:
            "This operation can no longer be cancelled. Call get_operation for its state."
        case .confirmationRequired:
            "This needs a confirmation the client could not ask for. Ask the user the prompt; if they agree, call again with the same arguments and confirmation set to the token."
        case .confirmationDeclined:
            "The confirmation was declined, so nothing was done."
        case .tooLarge(let bytes):
            "The file is larger than Fabric can send (\(bytes) bytes at most)."
        case .attachmentTooLarge(let bytes):
            "The attachment is \(bytes) bytes, larger than the \(AccessLimits.mediaRead) bytes (4 MiB) Fabric reads for a client. Nothing was read."
        case .fileNotAllowed(let rule):
            "Fabric does not send files from this location (\(rule.rawValue)). Choose a file in an ordinary folder of the home folder."
        case .fileUnreadable(.changed):
            "The file changed after it was allowed. Call again to ask again."
        case .fileUnreadable(.clientGone):
            "The client went away while the file was read. Call again."
        case .fileUnreadable(let reason):
            "The file could not be read (\(reason.rawValue))."
        case .fileNotPrepared(let reason):
            "The file could not be prepared for sending (\(reason.rawValue))."
        case .resultTooLarge:
            "The result is larger than Fabric sends in one answer. Ask for less with the tool's limit argument."
        case .fabricRestarted:
            "Fabric restarted while handling the call. Call again."
        case .internalFault(let reference):
            "Something went wrong inside Fabric (reference \(reference.text)). Try again; if it keeps happening, tell the user."
        case .domain(let failure):
            failure.sentence
        }
    }

    /// The `app.fabric/error` object: `{code, retryable, retry_after_seconds?, fact?, errcode?, ids?}`, `errcode` holding a
    /// code the specification defines and `ids` the labelled values the sentence leaves out (4.9): a stranger's server,
    /// a code the specification does not define that passed the code grammar.
    package var errorObject: JSONValue {
        var object: JSONObject = ["code": .string(code), "retryable": .bool(retryable)]
        if let retryAfterSeconds {
            object["retry_after_seconds"] = .number(JSONNumber(retryAfterSeconds))
        }
        if let fact {
            object["fact"] = .string(fact.text)
        }
        if case .invalidArgument(let fault) = self {
            object["path"] = .string(fault.path.description)
        }
        if case .accountRequired(let choices) = self {
            object["choices"] = .array(choices.map { .string($0.user.rawValue) })
        }
        if case .serverRefused(let kind) = self {
            switch RefusalCode(kind) {
            case .defined(let code): object["errcode"] = code.schemaJSON()
            case .unrecognized(let code?): object["ids"] = ["errcode": code.schemaJSON()]
            case .unrecognized(nil): break
            case .none: object["errcode"] = "no errcode"
            }
        }
        if case .confirmationRequired(let request) = self {
            object["prompt"] = .string(request.prompt.text)
            if case .issued(_, let token) = request {
                object["confirmation"] = .string(token.text)
            }
        }
        if case .tooLarge(let bytes) = self {
            object["limit_bytes"] = .number(JSONNumber(bytes))
        }
        if case .attachmentTooLarge(let bytes) = self {
            object["size_bytes"] = .number(JSONNumber(bytes))
            object["limit_bytes"] = .number(JSONNumber(Int64(AccessLimits.mediaRead)))
        }
        if case .fileNotAllowed(let rule) = self {
            object["rule"] = .string(rule.rawValue)
        }
        if case .clientNotApproved(let request) = self {
            object["request_code"] = .string(request.text)
        }
        if case .fileUnreadable(let reason) = self {
            object["reason"] = .string(reason.rawValue)
        }
        if case .fileNotPrepared(let reason) = self {
            object["reason"] = .string(reason.rawValue)
        }
        if case .serverUnreachable(let server) = self {
            object["ids"] = ["server": LabelledIdentifier(server).schemaJSON()]
        }
        return .object(object)
    }

    /// The tool execution error of a call (10.1): `isError`, one text block, no structured content.
    package var resultBody: ToolResultBody {
        ToolResultBody(content: [.text(message)], structured: nil, status: .error, meta: ["app.fabric/error": errorObject])
    }

    /// The rule's wire name.
    private static func ruleName(_ fault: SchemaFault) -> String {
        switch fault {
        case .missing: "required"
        case .unknown: "unknown_member"
        case .invalid(_, let rule): rule.name.description
        }
    }
}

/// The fixed JSON-RPC error of each `ToolError` a resource read or prompt can hit (agent access 10.1), one exhaustive
/// `switch` with no `default`, so a new case does not compile until it is mapped.
extension ToolError {
    /// The JSON-RPC fault answering a read in `era`.
    package func readFault(era: MCPEra) -> MCPFault {
        MCPFault(code: readCode(era: era), message: message, data: errorObject)
    }

    /// The code of 10.1's resource table.
    package func readCode(era: MCPEra) -> RPCErrorCode {
        switch self {
        case .clientNotApproved, .clientDenied, .clientUnidentifiable:
            .notApproved
        case .rateLimited, .busy, .tooManyWaits:
            .busy
        case .fabricRestarted:
            .restarted
        case .accountUnavailable, .waitingForOwner, .serverUnreachable, .factsUnknown:
            .unavailable
        case .scopeInsufficient, .notSupported, .needsFullAccount, .notPermittedInConversation, .notInConversation, .serverRefused,
            .personBlocked, .otherServerNotAllowed, .encryptedConversationsExcluded, .notCancellable, .confirmationRequired, .confirmationDeclined, .fileNotAllowed, .fileUnreadable, .fileNotPrepared:
            .refused
        case .resultTooLarge, .tooLarge, .attachmentTooLarge:
            .tooLarge
        case .cursorExpired:
            .cursorExpired
        case .accountNotFound, .conversationNotFound, .eventNotFound, .personNotFound, .operationNotFound, .noPendingInvite:
            Self.notFound(era: era)
        case .invalidArgument, .accountRequired, .cursorInvalid, .requestIdConflict:
            .invalidParams
        case .internalFault:
            .internalError
        case .domain(let failure):
            failure.registration.retryable ? .unavailable : .refused
        }
    }

    /// `-32602` modern, `-32002` on the legacy revisions that define it.
    private static func notFound(era: MCPEra) -> RPCErrorCode {
        switch era {
        case .modern: .invalidParams
        case .legacy: .resourceNotFound
        }
    }
}
