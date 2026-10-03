internal import FabricCore
package import FabricStore
internal import os

/// Moves commands from the inbox into intents, exactly once, in lane order (backbone 4.2, DC 5.6).
///
/// A call reads the inbox in pages of up to 256 rows in `seq` order, each page starting after the last row of
/// the one before, so rows that stay in the inbox never hide later ones. Each page is one fenced transaction
/// that skips every command with an `imported_command` tombstone, runs each remaining kind's
/// `CommandHandler` and writes its tombstone; the finished rows are then deleted from the inbox. Exactly-once
/// import rests on the tombstone, never on the intent row surviving or on the delete succeeding (attack
/// R1-IC-10). A tombstone is pruned only on the last page of a call, which has then read the whole inbox, when
/// no page of the call found its row.
///
/// A row whose kind or payload version this build does not know is left in the inbox with no tombstone, and
/// its lane stops at it for the rest of the call, so later rows of the lane keep their order behind it; other
/// lanes and independent commands continue on this page and later ones (attack R2-INTEGRITY-11). The first
/// owner whose build knows the kind imports it in order.
///
/// ```swift
/// let importer = CommandImporter(inbox: inbox, writer: writer, handlers: handlers)
/// try await importer.run(wakeups: trigger.wakeups)
/// ```
package actor CommandImporter {
    /// The most rows one page reads.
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

    /// Reads the whole inbox once, page after page, and imports every row this build can import.
    ///
    /// Rows left in the inbox (waiting, unreadable, or finished but not deleted because a delete failed) are
    /// paged past, so a call always ends after the last row; a failed delete is retried by the next call
    /// (backbone 4.2). The last row of a page stays in the inbox until the next page has been read: `seq` is a
    /// plain rowid, which SQLite reuses after its largest value is deleted, and a row appended meanwhile must
    /// get a `seq` after the page's cursor, or a later page could import a newer row of its lane first.
    package func importPending() async throws(StoreFailure) -> ImportReport {
        var report = ImportReport()
        var progress = ImportProgress()
        while true {
            let entries = try await inbox.entries(from: progress.position, limit: Self.batchSize)
            progress.readIDs.formUnion(entries.map(\.commandID.bytes))
            let end: PageEnd =
                switch entries.last {
                case .some(let last) where entries.count >= Self.batchSize: .continuesAfter(last)
                case .some, .none: .reachedEnd
                }
            let pruning: TombstonePruning =
                switch end {
                case .reachedEnd: .prune(keeping: progress.readIDs)
                case .continuesAfter: .deferred
                }
            let pass = try await importPass(entries, blockedLanes: progress.blockedLanes, pruning: pruning)
            report.absorb(pass)
            progress.blockedLanes = pass.blockedLanes
            let finished = pass.imported + pass.alreadyImported
            let previousAnchor = progress.anchor.map { [$0] } ?? []
            switch end {
            case .reachedEnd:
                await removeFinished(previousAnchor + finished)
                return report
            case .continuesAfter(let last):
                let anchor = finished.first { $0 == last.commandID }
                await removeFinished(previousAnchor + finished.filter { $0 != last.commandID })
                progress.anchor = anchor
                progress.position = .after(last.sequence)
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

    /// Deletes rows the call finished (imported now or earlier); a failure is logged and left to a later
    /// call, since the tombstones already make the import exactly once.
    private func removeFinished(_ finished: [CommandID]) async {
        guard !finished.isEmpty else {
            return
        }
        do {
            try await inbox.deleteImported(finished)
        } catch {
            Log.intents.error(
                "imported commands stay in the inbox until a later pass: \(String(describing: error), privacy: .public)")
        }
    }

    /// One import transaction over one page; `blockedLanes` are the lanes earlier pages of the call left
    /// waiting.
    private func importPass(_ entries: [InboxEntry], blockedLanes: Set<String>, pruning: TombstonePruning)
        async throws(StoreFailure) -> ImportPass
    {
        let handlers = handlers
        let trace = TraceID.random()
        return try await writer.write(.commandImport(trace), context: context.context()) { txn throws(StoreFailure) in
            let tombstoned = Set(try txn.query(TombstoneQuery.all, NoBindings()))
            if case .prune(let present) = pruning {
                for gone in tombstoned.subtracting(present) {
                    try txn.execute(TombstoneStatement.delete, gone, effect: .bookkeeping)
                }
            }
            var pass = ImportPass(blockedLanes: blockedLanes)
            for entry in entries {
                switch entry {
                case .unreadable(_, let id, let location):
                    Log.intents.fault(
                        "command \(id.description, privacy: .public) is unreadable at \(location.column, privacy: .public); left in the inbox")
                    pass.unreadable.append(id)
                case .readable(let row):
                    let outcome = try Self.importRow(
                        row, tombstoned: tombstoned, blockedLanes: pass.blockedLanes, handlers: handlers, in: &txn)
                    pass.record(outcome, for: row.id)
                    if case .waiting = outcome, case .serial(let lane) = row.lane {
                        pass.blockedLanes.insert(lane)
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
    /// Up to `limit` rows from `position` on, in arrival order.
    func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry]
    /// Deletes imported rows.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure)
}

/// Where a read of the inbox starts.
package enum InboxPosition: Sendable, Hashable {
    /// At the oldest row.
    case oldest
    /// At the first row after this position.
    case after(InboxSequence)
}

/// The inbox database is the importer's inbox.
///
/// `InboxWriter` (FabricStore) reads only the oldest rows, so a read after a position reads the oldest rows
/// and drops those up to the position, widening the read until it holds `limit` later rows or the whole
/// inbox. The importer keeps few rows in the inbox (waiting and unreadable rows, one page's last row, rows
/// whose delete failed), so the rows read and dropped stay few. A package request asks FabricStore for
/// `InboxWriter.entries(after:limit:)` (`WHERE seq > ? ORDER BY seq LIMIT ?`), which this conformance then
/// forwards to.
extension InboxWriter: CommandInbox {
    /// The rows from `position` on.
    package func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        switch position {
        case .oldest: try await entries(limit: limit)
        case .after(let sequence): try await entries(after: sequence, limit: limit, reading: limit)
        }
    }

    /// Up to `limit` rows after `sequence`, out of the oldest `window` rows, widened to the rows up to
    /// `sequence` plus `limit` while the window is full and holds fewer than `limit` later rows; every
    /// widening reads at least one more row, so the reads end.
    private func entries(after sequence: InboxSequence, limit: Int, reading window: Int)
        async throws(StoreFailure) -> [InboxEntry]
    {
        let oldest = try await entries(limit: window)
        let passed = oldest.prefix { $0.sequence <= sequence }.count
        let later = Array(oldest.dropFirst(passed).prefix(limit))
        let widened = passed.addingReportingOverflow(limit)
        guard later.count < limit, oldest.count >= window, !widened.overflow, widened.partialValue > window else {
            return later
        }
        return try await entries(after: sequence, limit: limit, reading: widened.partialValue)
    }
}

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

    /// Adds one page; a call reads every row once.
    fileprivate mutating func absorb(_ pass: ImportPass) {
        imported += pass.imported
        alreadyImported += pass.alreadyImported
        waiting += pass.waiting
        unreadable += pass.unreadable
    }
}

/// What one page's transaction did.
private struct ImportPass: Sendable {
    /// The serial lanes a waiting row holds, from earlier pages of the call and this one.
    var blockedLanes: Set<String>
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

/// Where one call of `importPending` stands between pages.
private struct ImportProgress: Sendable {
    /// Where the next page starts.
    var position = InboxPosition.oldest
    /// The serial lanes a waiting row holds for the rest of the call.
    var blockedLanes: Set<String> = []
    /// The command IDs of every row the call read, for tombstone pruning on its last page.
    var readIDs: Set<[UInt8]> = []
    /// The previous page's last row when it was finished: it stays in the inbox until the next page has been
    /// read, so rows appended meanwhile get a later `seq` (`importPending`), and is deleted with that page's
    /// rows.
    var anchor: CommandID?
}

/// Whether a page reached the end of the inbox.
private enum PageEnd: Sendable {
    /// The page held fewer rows than a full page: the call has read the whole inbox.
    case reachedEnd
    /// The page was full; the next one starts after this row.
    case continuesAfter(InboxEntry)
}

/// Whether a page's transaction prunes tombstones.
private enum TombstonePruning: Sendable {
    /// Not yet: later pages may still find their rows.
    case deferred
    /// The call read the whole inbox: tombstones of commands outside these IDs lost their rows.
    case prune(keeping: Set<[UInt8]>)
}

/// Why the import loop ended.
private enum ImporterExit: Sendable {
    /// The writer was fenced.
    case ownershipLost
    /// The task was cancelled.
    case cancelled
}

/// The identity and position of an inbox entry whatever its readability, for paging and tombstone pruning.
extension InboxEntry {
    /// The command ID of a readable or unreadable row.
    fileprivate var commandID: CommandID {
        switch self {
        case .readable(let row): row.id
        case .unreadable(_, let id, _): id
        }
    }

    /// The position of a readable or unreadable row.
    fileprivate var sequence: InboxSequence {
        switch self {
        case .readable(let row): row.sequence
        case .unreadable(let sequence, _, _): sequence
        }
    }
}
