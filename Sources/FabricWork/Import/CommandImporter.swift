internal import FabricCore
package import FabricStore
internal import os

/// Moves commands from the inbox into intents, exactly once, in lane order (backbone 4.2, DC 5.6).
///
/// A pass reads up to 256 inbox rows in `seq` order and, in one fenced transaction, skips every command that
/// has an `imported_command` tombstone, runs each remaining kind's `CommandHandler` and writes its tombstone;
/// a second step deletes the imported rows from the inbox. Exactly-once import rests on the tombstone, never
/// on the intent row surviving or on the delete succeeding (attack R1-IC-10). A tombstone is pruned only by a
/// later pass that read the whole inbox and found its row gone.
///
/// A row whose kind or payload version this build does not know is left in the inbox with no tombstone, and
/// its lane stops at it, so later rows of the lane keep their order behind it; other lanes continue
/// (attack R2-INTEGRITY-11). The first owner whose build knows the kind imports it in order.
///
/// Limitation: every pass reads the oldest 256 rows, because `InboxWriter` offers no read that starts after a
/// given `seq`. When 256 or more rows at the head of the inbox stay there (kinds this build does not know, or
/// rows behind them in their lanes), rows after them in other lanes are not read until a build that knows
/// those kinds imports them, and while deletes keep failing no row after the first 256 is read. Paging past
/// the last `seq` read needs `entries(after:limit:)` on `InboxWriter` (FabricStore); until then the
/// limitation is pinned by `fullBatchOfWaitingRowsHidesLaterLanes`.
///
/// ```swift
/// let importer = CommandImporter(inbox: inbox, writer: writer, handlers: handlers)
/// try await importer.run(wakeups: trigger.wakeups)
/// ```
package actor CommandImporter {
    /// The most rows one pass reads.
    package static let batchSize = 256

    /// The account's inbox.
    private let inbox: any CommandInbox
    /// The fenced writer, proof of ownership.
    private let writer: FencedWriter
    /// The handlers this build knows.
    private let handlers: CommandHandlerRegistry
    /// The context of import transactions.
    private let context: WriteContextSource

    /// An importer for one owned account.
    package init(
        inbox: any CommandInbox, writer: FencedWriter, handlers: CommandHandlerRegistry,
        context: WriteContextSource = .withoutAttention
    ) {
        self.inbox = inbox
        self.writer = writer
        self.handlers = handlers
        self.context = context
    }

    /// Imports until the inbox holds only rows this build cannot import yet, or until a delete fails.
    ///
    /// A full batch is followed by another pass only after its finished rows left the inbox: the next read
    /// starts at the oldest row again, so after a failed delete (`diskFull`, `busy`) it would return the same
    /// rows, all already imported, forever. The call returns instead, and the next wakeup or safety-net pass
    /// retries the delete (backbone 4.2).
    package func importPending() async throws(StoreFailure) -> ImportReport {
        var report = ImportReport()
        while true {
            let entries = try await inbox.entries(limit: Self.batchSize)
            let pass = try await importPass(entries)
            report.absorb(pass)
            let cleanup = await removeFinished(pass.imported + pass.alreadyImported)
            guard entries.count == Self.batchSize, case .deleted = cleanup else {
                return report
            }
        }
    }

    /// Imports on every wakeup (submissions of any process, acquisition) and on a safety-net timer (backbone
    /// 4.2, 2.5) until the task is cancelled or ownership is lost.
    package func run(
        wakeups: AsyncStream<Void>, clock: any Clock<Duration> = ContinuousClock(),
        safetyNet: Duration = .seconds(300)
    ) async throws(WorkStop) {
        let timer = EngineClock(clock)
        let (passes, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let exit = await withDiscardingTaskGroup(returning: ImporterExit.self) { group in
            group.addTask {
                for await _ in wakeups {
                    sink.yield(())
                }
            }
            group.addTask {
                while true {
                    do {
                        try await timer.sleep(safetyNet)
                    } catch {
                        return
                    }
                    sink.yield(())
                }
            }
            sink.yield(())
            for await _ in passes {
                do throws(StoreFailure) {
                    _ = try await importPending()
                } catch .fenced {
                    group.cancelAll()
                    return .ownershipLost
                } catch {
                    Log.intents.error("command import pass failed: \(String(describing: error), privacy: .public)")
                }
            }
            group.cancelAll()
            return .cancelled
        }
        sink.finish()
        switch exit {
        case .ownershipLost: throw .ownershipLost
        case .cancelled: return
        }
    }

    /// Deletes the rows a pass finished (imported now or earlier); a failure is logged and left to a later
    /// pass, since the tombstones already make the import exactly once.
    private func removeFinished(_ finished: [CommandID]) async -> InboxCleanup {
        guard !finished.isEmpty else {
            return .nothingFinished
        }
        do {
            try await inbox.deleteImported(finished)
            return .deleted
        } catch {
            Log.intents.error(
                "imported commands stay in the inbox until a later pass: \(String(describing: error), privacy: .public)")
            return .deleteFailed
        }
    }

    /// One import transaction over the rows read.
    private func importPass(_ entries: [InboxEntry]) async throws(StoreFailure) -> ImportPass {
        let handlers = handlers
        let complete = entries.count < Self.batchSize
        let trace = TraceID.random()
        return try await writer.write(.commandImport(trace), context: context.context()) { txn throws(StoreFailure) in
            let tombstoned = Set(try txn.query(TombstoneQuery.all, NoBindings()))
            if complete {
                let present = Set(entries.map(\.commandID.bytes))
                for gone in tombstoned.subtracting(present) {
                    try txn.execute(TombstoneStatement.delete, gone, effect: .bookkeeping)
                }
            }
            var pass = ImportPass()
            var blockedLanes: Set<String> = []
            for entry in entries {
                switch entry {
                case .unreadable(_, let id, let location):
                    Log.intents.fault(
                        "command \(id.description, privacy: .public) is unreadable at \(location.column, privacy: .public); left in the inbox")
                    pass.unreadable.append(id)
                case .readable(let row):
                    let outcome = try Self.importRow(
                        row, tombstoned: tombstoned, blockedLanes: blockedLanes, handlers: handlers, in: &txn)
                    pass.record(outcome, for: row.id)
                    if case .waiting = outcome, case .serial(let lane) = row.lane {
                        blockedLanes.insert(lane)
                    }
                }
            }
            return pass
        }.value
    }

    /// Imports one readable row, or reports why it stays in the inbox.
    private static func importRow(
        _ row: InboxRow, tombstoned: Set<[UInt8]>, blockedLanes: Set<String>, handlers: CommandHandlerRegistry,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RowImport {
        if case .serial(let lane) = row.lane, blockedLanes.contains(lane) {
            return .waiting
        }
        guard !tombstoned.contains(row.id.bytes) else {
            return .alreadyImported
        }
        guard let handler = handlers.handler(for: row.kind, version: row.payloadVersion) else {
            Log.intents.notice(
                "command \(row.id.description, privacy: .public) of kind \(row.kind.rawValue, privacy: .public) version \(row.payloadVersion.value, privacy: .public) waits for a build that knows it")
            return .waiting
        }
        let envelope: DecodedCommandEnvelope
        do {
            envelope = try CommandEnvelope.decode(row.envelope)
        } catch {
            Log.intents.fault("command \(row.id.description, privacy: .public) has an undecodable envelope; left in the inbox")
            return .waiting
        }
        let context = ImportedCommandContext(
            id: row.id, origin: envelope.origin, sequence: row.sequence, trace: row.trace)
        do throws(StoreFailure) {
            return try txn.isolated(.account) { txn throws(StoreFailure) -> RowImport in
                do throws(CommandHandlingFailure) {
                    try handler.box.handle(context: context, payload: envelope.payload, version: row.payloadVersion, in: &txn)
                } catch {
                    switch error {
                    case .undecodablePayload:
                        Log.intents.fault(
                            "command \(row.id.description, privacy: .public) has an undecodable payload; left in the inbox")
                        return .waiting
                    case .store(let failure):
                        throw failure
                    }
                }
                try txn.execute(TombstoneStatement.insert, row.id.bytes, effect: .bookkeeping)
                return .imported
            }
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            Log.intents.fault(
                "handler of command \(row.id.description, privacy: .public) failed: \(String(describing: error), privacy: .public); left in the inbox")
            return .waiting
        }
    }
}

/// The inbox as the importer uses it; `InboxWriter` is the production conformance, tests wrap it to inject
/// failures (a failing delete, BB-A25).
package protocol CommandInbox: Sendable {
    /// Up to `limit` rows in arrival order.
    func entries(limit: Int) async throws(StoreFailure) -> [InboxEntry]
    /// Deletes imported rows.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure)
}

/// The inbox database is the importer's inbox.
extension InboxWriter: CommandInbox {}

/// What import passes did, in arrival order.
package struct ImportReport: Sendable, Equatable {
    /// Commands imported now.
    package private(set) var imported: [CommandID] = []
    /// Commands found already imported (a delete that failed or a crash before it).
    package private(set) var alreadyImported: [CommandID] = []
    /// Commands left in the inbox for a build that knows them, or behind such a command in their lane.
    package private(set) var waiting: [CommandID] = []
    /// Rows whose envelope could not be unsealed.
    package private(set) var unreadable: [CommandID] = []

    /// An empty report.
    package init() {}

    /// Adds one pass.
    fileprivate mutating func absorb(_ pass: ImportPass) {
        imported += pass.imported
        alreadyImported += pass.alreadyImported
        waiting = pass.waiting
        unreadable = pass.unreadable
    }
}

/// What one pass did.
private struct ImportPass: Sendable {
    /// Imported now.
    var imported: [CommandID] = []
    /// Already imported earlier.
    var alreadyImported: [CommandID] = []
    /// Left in the inbox.
    var waiting: [CommandID] = []
    /// Unreadable.
    var unreadable: [CommandID] = []

    /// Records one row's outcome.
    mutating func record(_ outcome: RowImport, for id: CommandID) {
        switch outcome {
        case .imported: imported.append(id)
        case .alreadyImported: alreadyImported.append(id)
        case .waiting: waiting.append(id)
        }
    }
}

/// What happened to one readable row.
private enum RowImport: Sendable {
    /// Its handler ran and its tombstone was written.
    case imported
    /// Its tombstone already existed.
    case alreadyImported
    /// It stays in the inbox and holds its lane.
    case waiting
}

/// What happened to the rows one pass finished.
private enum InboxCleanup: Sendable {
    /// They were deleted from the inbox: the next read sees later rows.
    case deleted
    /// The pass finished no row: the inbox holds only rows this build leaves there.
    case nothingFinished
    /// The delete failed: the next read would see the same rows.
    case deleteFailed
}

/// Why the import loop ended.
private enum ImporterExit: Sendable {
    /// The writer was fenced.
    case ownershipLost
    /// The task was cancelled.
    case cancelled
}

/// The identity of an inbox entry whatever its readability, for tombstone pruning.
extension InboxEntry {
    /// The command ID of a readable or unreadable row.
    fileprivate var commandID: CommandID {
        switch self {
        case .readable(let row): row.id
        case .unreadable(_, let id, _): id
        }
    }
}
