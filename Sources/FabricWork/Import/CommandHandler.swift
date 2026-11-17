package import FabricCore
package import FabricJSON
package import FabricStore

/// Turns one imported command into intents and local echo rows inside the import transaction (backbone 4.2,
/// 4.3; DC 5.6). Implemented by the subsystem that owns the command kind.
///
/// A handler creates its intents through `IntentCreator`, which never queues the same live work twice; the
/// importer has already checked the `imported_command` tombstone, so a handler never sees a command twice.
///
/// ```swift
/// struct SendHandler: CommandHandler {
///     typealias Payload = SendCommand
///     let creator: IntentCreator
///     func handle(_ command: ImportedCommand<SendCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
///         _ = try creator.insert(NewIntent<SendKind>(command: command.context, payload: command.payload.intent), in: &txn)
///     }
/// }
/// ```
package protocol CommandHandler: Sendable {
    /// The command's payload type.
    associatedtype Payload: CommandPayload
    /// Decodes a payload stored at `version`, one of `Payload.payloadVersions`.
    static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> Payload
    /// Creates the command's intents and echo rows.
    func handle(_ command: ImportedCommand<Payload>, in txn: inout WriteTransaction) throws(StoreFailure)
    /// Imports the command as `handle` does and says how the import ended, which an agent-access command's kept row
    /// records (`AgentCommands`): a handler whose import can decline what the command asks (a cancel that comes too
    /// late) reports it here, so the command's status reads `failed` with its kind's meaning instead of `succeeded`.
    func handleReporting(_ command: ImportedCommand<Payload>, in txn: inout WriteTransaction) throws(StoreFailure) -> ImportEnd
}

extension CommandHandler {
    /// A payload with one encoding decodes every version with `Payload(json:)`.
    package static func decodePayload(_ json: JSONView, version: PayloadVersion) throws(JSONDecodingError) -> Payload {
        try Payload(json: json)
    }

    /// `handle`, and the import did what the command asked.
    package func handleReporting(_ command: ImportedCommand<Payload>, in txn: inout WriteTransaction) throws(StoreFailure) -> ImportEnd {
        try handle(command, in: &txn)
        return .done
    }
}

/// How an imported command's import ended (`CommandHandler.handleReporting`).
package enum ImportEnd: Sendable, Equatable {
    /// The import did what the command asked, or made the intents that will.
    case done
    /// The import declined what the command asked; an agent-access command's status then reads `failed` with
    /// `reason`, whose meaning its kind's registration gives (`RegisteredCommandPayload.failure(of:)`).
    case declined(TerminalReason)
}

/// A command read from the inbox and decoded for its handler.
package struct ImportedCommand<Payload: CommandPayload>: Sendable {
    /// The command's identity, origin, inbox position and trace.
    package let context: ImportedCommandContext
    /// The decoded payload.
    package let payload: Payload

    /// A command from its context and payload: the importer's own, or a handler that hands its command on as another
    /// payload under the same identity (a notification's reply becoming the send it asks for).
    package init(context: ImportedCommandContext, payload: Payload) {
        self.context = context
        self.payload = payload
    }
}

/// What a handler knows about an imported command besides its payload.
package struct ImportedCommandContext: Sendable, Equatable {
    /// The command's identity, which a command-born intent takes as its intent ID.
    package let id: CommandID
    /// Where the command came from; kept on the intent as `IntentSource.command`.
    package let origin: CommandOrigin
    /// Its position in the inbox.
    package let sequence: InboxSequence
    /// The trace carried through import.
    package let trace: TraceID
}

/// The command handlers one account's runtime knows (backbone 10.3).
///
/// A row whose kind is not registered here, or whose payload version is outside its handler's declared
/// versions, is not imported: it stays in the inbox and holds its lane (attack R2-INTEGRITY-11).
package struct CommandHandlerRegistry: Sendable {
    /// Handlers by command kind.
    private var handlers: [CommandKindID: RegisteredHandler] = [:]

    /// An empty registry.
    package init() {}

    /// Registers a handler for its payload's kind.
    package mutating func register<Handler: CommandHandler>(_ handler: Handler) throws(CommandRegistrationError) {
        let kind = Handler.Payload.kind
        guard handlers[kind] == nil else {
            throw .duplicateKind(kind)
        }
        let versions: PayloadVersionRange
        do {
            versions = try PayloadVersionRange(Handler.Payload.payloadVersions)
        } catch {
            throw .invalidPayloadVersions(kind, error)
        }
        handlers[kind] = RegisteredHandler(versions: versions, box: HandlerBox(handler: handler))
    }

    /// This registry with the handler of `kind` also registered for the kind `alias` (CR-W10-3-1), for a composition
    /// that stands in for a later release knowing a command kind this build does not (`FabricRuntime.RegistrationRelease`,
    /// BB-A30): a row of kind `alias` is decoded and handled exactly as one of `kind`, while a build without the alias
    /// leaves it in the inbox holding its lane. Production compositions never call it.
    package func aliasing(_ kind: CommandKindID, as alias: CommandKindID) throws(RegistryVariantError) -> CommandHandlerRegistry {
        guard let registered = handlers[kind] else {
            throw .commandKindNotRegistered(kind)
        }
        guard handlers[alias] == nil else {
            throw .commandKindTaken(alias)
        }
        var copy = self
        copy.handlers[alias] = registered
        return copy
    }

    /// The handler of a stored kind, when this build knows the kind and reads the version.
    func handler(for kind: InboxCommandKind, version: PayloadVersion) -> RegisteredHandler? {
        handlers[CommandKindID(kind.rawValue)].flatMap { $0.versions.reads(version) ? $0 : nil }
    }
}

/// One registered handler with its validated payload versions.
struct RegisteredHandler: Sendable {
    /// The versions it reads.
    let versions: PayloadVersionRange
    /// The erased handler.
    let box: any ErasedCommandHandler
}

/// A command handler with its payload type erased.
protocol ErasedCommandHandler: Sendable {
    /// Decodes the payload and runs the handler; returns how the import ended.
    func handle(
        context: ImportedCommandContext, payload: JSONView, version: PayloadVersion, in txn: inout WriteTransaction
    ) throws(CommandHandlingFailure) -> ImportEnd
}

/// The erasing box of one handler.
struct HandlerBox<Handler: CommandHandler>: ErasedCommandHandler {
    /// The handler.
    let handler: Handler

    /// Decodes the payload at its version and runs the handler.
    func handle(
        context: ImportedCommandContext, payload: JSONView, version: PayloadVersion, in txn: inout WriteTransaction
    ) throws(CommandHandlingFailure) -> ImportEnd {
        let decoded: Handler.Payload
        do {
            decoded = try Handler.decodePayload(payload, version: version)
        } catch {
            throw .undecodablePayload(error)
        }
        do {
            return try handler.handleReporting(ImportedCommand(context: context, payload: decoded), in: &txn)
        } catch {
            throw .store(error)
        }
    }
}

/// Why one command could not be handled.
enum CommandHandlingFailure: Error, Sendable, Equatable {
    /// The payload of a known version did not decode: the row is left in the inbox and holds its lane.
    case undecodablePayload(JSONDecodingError)
    /// The handler's writes failed.
    case store(StoreFailure)
}

/// Why a handler could not be registered.
package enum CommandRegistrationError: Error, Sendable, Equatable {
    /// Another handler already handles this kind.
    case duplicateKind(CommandKindID)
    /// The payload's versions are not valid.
    case invalidPayloadVersions(CommandKindID, PayloadVersionRangeError)
}
