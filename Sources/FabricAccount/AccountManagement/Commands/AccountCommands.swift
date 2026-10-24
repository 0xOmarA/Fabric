internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The command of one account operation (EI 1.34 commands `deleteDevices`, `renameDevice`, `changePassword`,
/// `deactivateAccount`, `logoutAll`, and ES's `edge.profileEdit`, `edge.adminModeration`): the settings UI records it in the
/// inbox from any process, and the owner's import turns it into the operation's intent (backbone 4.2, 4.3). The
/// command kind is the intent kind's identifier and the payload is the operation itself.
///
/// ```swift
/// let command = try Command(AccountOperationCommand(RenameDeviceOperation(device: id, name: name)),
///                           lane: .serial(.accountSecurity), origin: .ui)
/// _ = try await submitter.submit(command)
/// ```
package struct AccountOperationCommand<Operation: AccountOperation>: CommandPayload {
    /// The operation's kind as a command kind.
    package static var kind: CommandKindID { CommandKindID(Operation.kindID.rawValue) }
    /// One payload encoding so far.
    package static var payloadVersions: DeclaredPayloadVersions { .firstOnly }

    /// The operation.
    package let operation: Operation

    /// The command of `operation`.
    package init(_ operation: Operation) {
        self.operation = operation
    }

    /// Decodes the operation.
    package init(json: JSONView) throws(JSONDecodingError) {
        operation = try Operation(json: json)
    }

    /// Encodes the operation.
    package func jsonValue() -> JSONValue {
        operation.jsonValue()
    }
}

/// Imports an `AccountOperationCommand` as its operation's intent, with the command's identity.
package struct AccountOperationHandler<Operation: AccountOperation>: CommandHandler {
    /// Creates the intent.
    private let creator: IntentCreator

    /// A handler creating intents through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Inserts the operation's intent.
    package func handle(_ command: ImportedCommand<AccountOperationCommand<Operation>>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        _ = try creator.insert(
            NewIntent<AccountOperationKind<Operation>>(command: command.context, payload: AccountOperationPayload(command.payload.operation)),
            in: &txn)
    }
}

/// `edge.deviceManagement` (ES 3.x, 1.8.11): Settings → Sessions renames or removes devices, and answers the offer of
/// the old sessions of this Mac's retired stores (EI 1.12 `retiredSessionsOffered`). One code path per operation
/// (Law 18): a rename or removal becomes EI's `account.renameDevice` or `account.deleteDevices` intent, and the answer
/// is recorded on the checklist item in the import transaction (`DeviceBootstrap.record`).
package enum DeviceManagementCommand: CommandPayload {
    /// `edge.deviceManagement`.
    package static let kind = CommandKindID("edge.deviceManagement")
    /// Version 2 adds `answerOldSessions`; version 1 payloads still decode.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// Renames a device.
    case rename(RenameDeviceOperation)
    /// Deletes devices.
    case delete(DeleteDevicesOperation)
    /// The user answered the offer of the old sessions: removed them (after the deletion succeeded) or declined it.
    case answerOldSessions(OldSessionsAnswer)

    /// Decodes `{"action": "rename" | "delete", "operation": {...}}` or `{"action": "answerOldSessions", "answer":
    /// "removed" | "declined"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "action") {
        case "rename": self = .rename(try json.decode(RenameDeviceOperation.self, at: "operation"))
        case "delete": self = .delete(try json.decode(DeleteDevicesOperation.self, at: "operation"))
        case "answerOldSessions":
            switch try json.decode(String.self, at: "answer") {
            case "removed": self = .answerOldSessions(.removed)
            case "declined": self = .answerOldSessions(.declined)
            default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.deviceManagement.answer")))
            }
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.deviceManagement.action")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .rename(let operation): ["action": "rename", "operation": operation.jsonValue()]
        case .delete(let operation): ["action": "delete", "operation": operation.jsonValue()]
        case .answerOldSessions(.removed): ["action": "answerOldSessions", "answer": "removed"]
        case .answerOldSessions(.declined): ["action": "answerOldSessions", "answer": "declined"]
        }
    }
}

/// The user's answer to the offer of the old sessions of this Mac (EI 1.12).
package enum OldSessionsAnswer: Sendable, Equatable {
    /// The old devices were removed (`account.deleteDevices` succeeded): the item is done.
    case removed
    /// The user declined: the item is declined and never offered again.
    case declined
}

/// Imports `edge.deviceManagement` as the matching account operation's intent.
package struct DeviceManagementHandler: CommandHandler {
    /// Creates the intent.
    private let creator: IntentCreator

    /// A handler creating intents through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Inserts `account.renameDevice` or `account.deleteDevices`, or records the answer to the old-sessions offer.
    package func handle(_ command: ImportedCommand<DeviceManagementCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch command.payload {
        case .rename(let operation):
            _ = try creator.insert(
                NewIntent<AccountOperationKind<RenameDeviceOperation>>(command: command.context, payload: AccountOperationPayload(operation)),
                in: &txn)
        case .delete(let operation):
            _ = try creator.insert(
                NewIntent<AccountOperationKind<DeleteDevicesOperation>>(command: command.context, payload: AccountOperationPayload(operation)),
                in: &txn)
        case .answerOldSessions(.removed):
            try DeviceBootstrap.record(.retiredSessionsOffered, as: .done, in: &txn)
        case .answerOldSessions(.declined):
            try DeviceBootstrap.record(.retiredSessionsOffered, as: .declined, in: &txn)
        }
    }
}

/// `edge.threePid` (ES 3.x): Settings → Email and phone adds or removes a contact; the command becomes EI's
/// `account.administrativeContact` intent.
package struct ThreePidCommand: CommandPayload {
    /// `edge.threePid`.
    package static let kind = CommandKindID("edge.threePid")
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The operation.
    package let operation: AdministrativeContactOperation

    /// The command of `operation`.
    package init(_ operation: AdministrativeContactOperation) {
        self.operation = operation
    }

    /// Decodes the operation.
    package init(json: JSONView) throws(JSONDecodingError) {
        operation = try AdministrativeContactOperation(json: json)
    }

    /// Encodes the operation.
    package func jsonValue() -> JSONValue {
        operation.jsonValue()
    }
}

/// Imports `edge.threePid` as an `account.administrativeContact` intent.
package struct ThreePidHandler: CommandHandler {
    /// Creates the intent.
    private let creator: IntentCreator

    /// A handler creating intents through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Inserts the intent.
    package func handle(_ command: ImportedCommand<ThreePidCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(
            NewIntent<AccountOperationKind<AdministrativeContactOperation>>(
                command: command.context, payload: AccountOperationPayload(command.payload.operation)),
            in: &txn)
    }
}

/// `account.provideInteractiveAuth` (EI 1.34 `provideInteractiveAuth(intent, authData)`): the sheet's reply to a
/// parked operation, recorded from any process and applied by the owner's import.
package struct InteractiveAuthCommand: CommandPayload {
    /// `account.provideInteractiveAuth`.
    package static let kind = CommandKindID("account.provideInteractiveAuth")
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The parked intent.
    package let intent: IntentID
    /// Its kind.
    package let operation: IntentKindID
    /// The reply.
    package let reply: InteractiveAuthReply

    /// A reply to `intent` of kind `operation`.
    package init(intent: IntentID, operation: IntentKindID, reply: InteractiveAuthReply) {
        self.intent = intent
        self.operation = operation
        self.reply = reply
    }

    /// Decodes `{"intent": hex, "operation": kind, "reply": {...}}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let hex = Array(try json.decode(String.self, at: "intent").utf8)
        let bytes = stride(from: 0, to: hex.count, by: 2).compactMap { offset -> UInt8? in
            guard offset + 1 < hex.count else { return nil }
            return UInt8(String(decoding: hex[offset...(offset + 1)], as: UTF8.self), radix: 16)
        }
        guard hex.count == 32, bytes.count == 16, let intent = try? IntentID(bytes: bytes) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "account.provideInteractiveAuth.intent")))
        }
        self.intent = intent
        operation = IntentKindID(try json.decode(String.self, at: "operation"))
        reply = try json.decode(InteractiveAuthReply.self, at: "reply")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "operation": .string(operation.rawValue), "reply": reply.jsonValue()]
    }
}

/// Applies `account.provideInteractiveAuth`: a submitted stage answer rewrites the parked intent's progress and
/// reopens it; a cancellation cancels it. Both run in the import transaction through `IntentControl`, which
/// refuses an intent whose bytes are frozen (it is no longer parked for authentication), so a late or repeated
/// reply changes nothing.
package struct InteractiveAuthHandler: CommandHandler {
    /// The control operations.
    private let control: IntentControl
    /// The interactive operations, by kind.
    private let operations: [IntentKindID: any AccountOperation.Type]

    /// A handler over the runtime's kinds for `operations`.
    package init(kinds: IntentKindRegistry, operations: [any AccountOperation.Type]) {
        control = IntentControl(kinds: kinds)
        self.operations = Dictionary(operations.map { ($0.kindID, $0) }, uniquingKeysWith: { $1 })
    }

    /// Applies the reply.
    package func handle(_ command: ImportedCommand<InteractiveAuthCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let operation = operations[command.payload.operation] else {
            Log.intents.error("interactive-auth reply for an unknown operation \(command.payload.operation, privacy: .public)")
            return
        }
        try apply(command.payload, as: operation, in: &txn)
    }

    /// Applies `reply` to an intent of `Operation`'s kind.
    private func apply<Operation: AccountOperation>(
        _ reply: InteractiveAuthCommand, as operation: Operation.Type, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        switch reply.reply {
        case .cancel:
            let outcome = try control.cancel(reply.intent, in: &txn)
            Log.intents.notice("interactive auth cancelled by the user: \(String(describing: outcome), privacy: .public)")
        case .submit(let attempt):
            let amended = try control.amend(reply.intent, as: AccountOperationKind<Operation>.self, in: &txn) { payload in
                guard case .awaitingUser = payload.authentication else {
                    return payload
                }
                return payload.with(.submitting(attempt))
            }
            guard case .applied = amended else {
                Log.intents.notice("interactive-auth reply not applied: \(String(describing: amended), privacy: .public)")
                return
            }
            _ = try control.reopen(reply.intent, in: &txn)
        }
    }
}

/// The account-management kinds and commands of one account (EI 1.34, ES 3.x), as `AccountRuntime` registers
/// them.
///
/// ```swift
/// try AccountManagement.register(into: &kinds, context: context)
/// try AccountManagement.registerHandlers(into: &handlers, kinds: kinds)
/// ```
package enum AccountManagement {
    /// The operations whose intents may park for user-interactive authentication.
    package static let interactiveOperations: [any AccountOperation.Type] = [
        DeleteDevicesOperation.self, ChangePasswordOperation.self, DeactivateAccountOperation.self,
        AdministrativeContactOperation.self,
    ]

    /// Registers every operation's intent kind.
    package static func register(into kinds: inout IntentKindRegistry, context: OperationContext) throws(IntentRegistrationError) {
        try kinds.register(AccountOperationKind<DeleteDevicesOperation>(context: context))
        try kinds.register(AccountOperationKind<RenameDeviceOperation>(context: context))
        try kinds.register(AccountOperationKind<ChangePasswordOperation>(context: context))
        try kinds.register(AccountOperationKind<DeactivateAccountOperation>(context: context))
        try kinds.register(AccountOperationKind<LogoutAllOperation>(context: context))
        try kinds.register(AccountOperationKind<AdministrativeContactOperation>(context: context))
        try kinds.register(AccountOperationKind<ProfileEditOperation>(context: context))
        try kinds.register(AccountOperationKind<AdminModerationOperation>(context: context))
    }

    /// Registers every command handler over `kinds` (which must hold the kinds of `register`).
    package static func registerHandlers(into handlers: inout CommandHandlerRegistry, kinds: IntentKindRegistry)
        throws(CommandRegistrationError)
    {
        let creator = IntentCreator(kinds: kinds)
        try handlers.register(AccountOperationHandler<DeleteDevicesOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<RenameDeviceOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<ChangePasswordOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<DeactivateAccountOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<LogoutAllOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<AdministrativeContactOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<ProfileEditOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<AdminModerationOperation>(creator: creator))
        try handlers.register(DeviceManagementHandler(creator: creator))
        try handlers.register(ThreePidHandler(creator: creator))
        try handlers.register(InteractiveAuthHandler(kinds: kinds, operations: interactiveOperations))
    }
}
