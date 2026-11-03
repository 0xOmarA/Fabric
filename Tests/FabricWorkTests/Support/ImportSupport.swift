import FabricCore
import FabricJSON
import FabricStore
import FabricWork
import Synchronization

/// An inbox whose delete can be made to fail, so an import's second step (deleting the imported rows) fails
/// while the tombstones committed (BB-A25).
final class FailingDeleteInbox: CommandInbox {
    /// The real inbox.
    private let inbox: InboxWriter
    /// Whether deletes fail.
    private let deletes: Mutex<DeleteBehaviour>

    /// Wraps an inbox with deletes behaving as `behaviour`.
    init(_ inbox: InboxWriter, deletes behaviour: DeleteBehaviour) {
        self.inbox = inbox
        deletes = Mutex(behaviour)
    }

    /// The real rows.
    func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        try await inbox.entries(from: position, limit: limit)
    }

    /// Makes later deletes behave as `behaviour`.
    func setDeletes(_ behaviour: DeleteBehaviour) {
        deletes.withLock { $0 = behaviour }
    }

    /// Fails with `diskFull`, or deletes.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure) {
        switch deletes.withLock({ $0 }) {
        case .fail: throw .diskFull
        case .work: try await inbox.deleteImported(ids)
        }
    }
}

/// An inbox that submits one command just before the importer reads its first page after a position, as
/// another process would while the importer pages through a long inbox.
final class SubmittingBetweenPagesInbox: CommandInbox {
    /// The real inbox.
    private let inbox: InboxWriter
    /// Submits the command.
    private let submitter: InboxCommandSubmitter
    /// The command to submit, until it is submitted.
    private let pending: Mutex<Command?>
    /// What the submission returned, once it ran.
    private let outcome: Mutex<[Result<CommandReceipt, CommandSubmitFailure>]>

    /// Wraps an inbox, submitting `command` through `submitter` before the first read after a position.
    init(_ inbox: InboxWriter, submitter: InboxCommandSubmitter, command: Command) {
        self.inbox = inbox
        self.submitter = submitter
        pending = Mutex(command)
        outcome = Mutex([])
    }

    /// What the submission returned: empty until it ran.
    var submissions: [Result<CommandReceipt, CommandSubmitFailure>] {
        outcome.withLock { $0 }
    }

    /// The real rows, after submitting the command on the first read after a position.
    func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        if case .after = position, let command = pending.withLock({ $0.take() }) {
            let result: Result<CommandReceipt, CommandSubmitFailure>
            do {
                result = .success(try await submitter.submit(command))
            } catch {
                result = .failure(error)
            }
            outcome.withLock { $0.append(result) }
        }
        return try await inbox.entries(from: position, limit: limit)
    }

    /// Deletes through the real inbox.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure) {
        try await inbox.deleteImported(ids)
    }
}

/// An inbox that records, at each delete, the generation of the signal it watches: the importer's `passEnds`, so a test
/// sees whether a call counted its own end before its deletes ran.
final class PassWatchingInbox: CommandInbox {
    /// The real inbox.
    private let inbox: InboxWriter
    /// The signal it reads at each delete, once set.
    private let watched = Mutex<WakeSignal?>(nil)
    /// The generations read, one per delete, in order.
    private let read = Mutex<[Int]>([])

    /// Wraps an inbox.
    init(_ inbox: InboxWriter) {
        self.inbox = inbox
    }

    /// Reads `signal`'s generation at each later delete.
    func watch(_ signal: WakeSignal) {
        watched.withLock { $0 = signal }
    }

    /// The generations read at the deletes so far.
    var generationsAtDeletes: [Int] {
        read.withLock { $0 }
    }

    /// The real rows.
    func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        try await inbox.entries(from: position, limit: limit)
    }

    /// Reads the watched generation, then deletes.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure) {
        if let generation = watched.withLock({ $0?.generation }) {
            read.withLock { $0.append(generation) }
        }
        try await inbox.deleteImported(ids)
    }
}

/// How `FailingDeleteInbox` deletes.
enum DeleteBehaviour: Sendable {
    /// Every delete fails.
    case fail
    /// Deletes work.
    case work
}

/// A command kind a newer build added: an older build's importer has no handler for it.
struct FutureCommand: CommandPayload {
    /// `test.future`.
    static let kind = CommandKindID("test.future")
    /// One version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    let room: RoomId
    /// The text.
    let body: String

    /// A future command.
    init(room: RoomId, body: String) {
        self.room = room
        self.body = body
    }

    /// Decodes `{room, body}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        body = try json.decode(String.self, at: "body")
    }

    /// Encodes `{room, body}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "body": .string(body)]
    }
}

/// The newer build's handler of `FutureCommand`: one send in the command's room.
struct FutureHandler: CommandHandler {
    /// Creates the intents.
    let creator: IntentCreator

    /// One send.
    func handle(_ command: ImportedCommand<FutureCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = SendPayload(room: command.payload.room, body: command.payload.body, txnId: .generate())
        _ = try creator.insert(NewIntent<SendKind>(command: command.context, payload: payload), in: &txn)
    }
}

/// The readable rows of an inbox, in order.
func readableRows(_ inbox: InboxWriter) async throws -> [InboxRow] {
    try await inbox.entries(limit: 1_000).compactMap { entry -> InboxRow? in
        guard case .readable(let row) = entry else {
            return nil
        }
        return row
    }
}
