package import FabricCore
package import FabricStore
internal import FabricJSON
internal import os

/// Moves commands from the inbox into intents, exactly once, in lane order (backbone 4.2, DC 5.6).
///
/// A call reads the inbox in pages of up to 256 rows (`ImportPageSize.standard`; a test passes a smaller page to
/// exercise paging with a handful of rows) in `seq` order, each page starting after the last row of the one before,
/// so rows that stay in the inbox never hide later ones. Each page is one fenced transaction
/// that skips every command with an `imported_command` tombstone, runs each remaining kind's
/// `CommandHandler` and writes its tombstone; the finished rows are then deleted from the inbox. Exactly-once
/// import rests on the tombstone, never on the intent row surviving or on the delete succeeding (attack
/// R1-IC-10). A tombstone is pruned only on the last page of a call, which has then read the whole inbox, when
/// no page of the call found its row.
///
/// A `work.withdrawCommand` is applied before its target can be imported: the call first reads every withdrawal in the
/// inbox, and the transaction of the page that holds a target's row tombstones the target, unless it was imported, and
/// marks it withdrawn before the page's rows are imported, so the target is dropped unimported; the withdrawal's own row
/// is tombstoned without a handler, keeping an agent's payload as every imported agent command does, so it reads
/// `succeeded` with its target (agent access 7.3). A target whose row has left the inbox is never marked: it was
/// imported, and its intent, its kind's data or its pruned tombstone say what became of it, so a withdrawal that
/// arrives after the command ran cannot make its status read `cancelled`.
///
/// A row whose kind or payload version this build does not know is left in the inbox with no tombstone, and
/// its lane stops at it for the rest of the call, so later rows of the lane keep their order behind it; other
/// lanes and independent commands continue on this page and later ones (attack R2-INTEGRITY-11). The first
/// owner whose build knows the kind imports it in order.
///
/// The run loop's waits (its wakeups, the safety net) are tracked waits of `time`'s activity and its children are tracked
/// tasks (backbone 3.7).
///
/// `passEnds` is notified as each call of `importPending()` ends, after its inbox deletes, whether it returned or threw,
/// so its generation counts the calls that ended. A test waits on it for a pass that leaves the store as it was (one
/// that imports nothing, or a regression that skips its pruning), which no read of the store can see (CR-W13-82).
///
/// ```swift
/// let importer = CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time)
/// try await importer.run(wakeups: trigger.wakeups)
/// ```
package actor CommandImporter {
    /// The account's inbox.
    private let inbox: any CommandInbox
    /// The fenced writer, proof of ownership.
    private let writer: FencedWriter
    /// The handlers this build knows.
    private let handlers: CommandHandlerRegistry
    /// The context of import transactions.
    private let context: WriteContextSource
    /// The clocks of the safety net and the context, and the activity of the run loop.
    private let time: TimeSource
    /// The most rows one page reads.
    private let pageSize: ImportPageSize
    /// The clock a created or reopened intent's connectivity bound starts on (`IntentWallTime`).
    private let wallClock: IntentWallClock
    /// Notified as each `importPending()` call ends; its generation is the number of calls that ended.
    package nonisolated let passEnds = WakeSignal()
    /// What decides whether a connected program's command may still be imported; `nil` imports every one.
    private let agentGate: (any AgentCommandGate)?
    /// The account, which the gate reads grants for.
    private let account: AccountKey?
    /// This build's stamp (`InboxStamp.build`): a command another build stamped, or none did, is an older version's.
    private let build: [UInt8]

    /// An importer for one owned account; with `agentGate`, a program's command the gate refuses is dropped unimported
    /// and one it cannot judge yet stays in the inbox.
    package init(
        inbox: any CommandInbox, writer: FencedWriter, handlers: CommandHandlerRegistry, time: TimeSource,
        pageSize: ImportPageSize = .standard, context: WriteContextSource = .withoutAttention, wallClock: IntentWallClock? = nil,
        agentGate: (any AgentCommandGate)? = nil, account: AccountKey? = nil, build: [UInt8] = CommandStamping.unbuilt
    ) {
        self.build = build
        self.agentGate = agentGate
        self.account = account
        self.inbox = inbox
        self.writer = writer
        self.handlers = handlers
        self.time = time
        self.wallClock = wallClock ?? .mac(of: time)
        self.pageSize = pageSize
        self.context = context
    }

    /// Reads the whole inbox once, page after page, and imports every row this build can import.
    ///
    /// Rows left in the inbox (waiting, unreadable, or finished but not deleted because a delete failed) are
    /// paged past, so a call always ends after the last row; a failed delete is retried by the next call
    /// (backbone 4.2). The last row of a page stays in the inbox until the next page has been read: `seq` is a
    /// plain rowid, which SQLite reuses after its largest value is deleted, and a row appended meanwhile must
    /// get a `seq` after the page's cursor, or a later page could import a newer row of its lane first.
    /// `passEnds` is notified once the call ended, however it ended.
    package func importPending() async throws(StoreFailure) -> ImportReport {
        defer { passEnds.notify() }
        var report = ImportReport()
        var progress = ImportProgress()
        let withdrawals = try await withdrawalTargets()
        while true {
            let entries = try await inbox.entries(from: progress.position, limit: pageSize.rows)
            progress.readIDs.formUnion(entries.map(\.commandID.bytes))
            let end: PageEnd =
                switch entries.last {
                case .some(let last) where entries.count >= pageSize.rows: .continuesAfter(last)
                case .some, .none: .reachedEnd
                }
            let pruning: TombstonePruning =
                switch end {
                case .reachedEnd: .prune(keeping: progress.readIDs)
                case .continuesAfter: .deferred
                }
            let gated = await gateVerdicts(entries)
            let onPage = withdrawals.intersection(entries.map(\.commandID)).union(gated.refused)
            let pass = try await importPass(
                entries, blockedLanes: progress.blockedLanes, pruning: pruning, withdrawing: onPage, deferring: gated.later)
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
    /// 4.2, 2.5) until the task is cancelled or ownership is lost. `wakeups` is the caller's stream; a tracked one
    /// (`ImportTrigger`, `TrackedFanOut`) keeps the forwarding child's wait tracked.
    package func run<Wakeups: AsyncSequence<Void, Never> & Sendable>(
        wakeups: Wakeups, safetyNet: Duration = .seconds(300)
    ) async throws(WorkStop) {
        let timer = OpenedClock.continuous(of: time)
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let passes = pair.stream
        let sink = pair.continuation
        let exit = await withTrackedDiscardingTaskGroup(in: time.activity, returning: ImporterExit.self) { group in
            group.addTask("work.import.wakeups") {
                for await _ in wakeups {
                    sink.yield(())
                }
            }
            group.addTask("work.import.safetyNet") {
                while true {
                    do {
                        try await timer.sleep(for: safetyNet)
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
                    Log.intents.error("command import pass failed: \(cases: error)")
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
                "imported commands stay in the inbox until a later pass: \(cases: error)")
        }
    }

    /// The targets of every `work.withdrawCommand` in the inbox (agent access 7.3), read before anything is imported, so
    /// a withdrawn command is dropped whatever page either row is on; each is applied on the page that holds its target.
    private func withdrawalTargets() async throws(StoreFailure) -> Set<CommandID> {
        var targets: Set<CommandID> = []
        for case .readable(let row) in try await inbox.withdrawals() {
            if let envelope = try? CommandEnvelope.decode(row.envelope), let withdrawal = try? WithdrawCommand(json: envelope.payload) {
                targets.insert(withdrawal.target)
            }
        }
        return targets
    }

    /// The gate's verdicts on the page's program commands: those it refuses, which are dropped as withdrawn ones are,
    /// and those it cannot judge yet, which wait. Without a gate, none.
    private func gateVerdicts(_ entries: [InboxEntry]) async -> (refused: Set<CommandID>, later: Set<CommandID>) {
        guard let agentGate, let account else {
            return ([], [])
        }
        var commands: [GatedCommand] = []
        for case .readable(let row) in entries where row.kind.rawValue != WithdrawCommand.kind.rawValue {
            guard let envelope = try? CommandEnvelope.decode(row.envelope), case .agentAccess(let origin) = envelope.origin,
                let payload = try? envelope.payload.value()
            else {
                continue
            }
            commands.append(GatedCommand(id: row.id, kind: CommandKindID(row.kind.rawValue), payload: payload, origin: origin))
        }
        guard !commands.isEmpty else {
            return ([], [])
        }
        let verdicts = await agentGate.verdicts(commands, account: account)
        var refused: Set<CommandID> = []
        var later: Set<CommandID> = []
        for (id, verdict) in verdicts {
            switch verdict {
            case .admit: break
            case .refuse: refused.insert(id)
            case .later: later.insert(id)
            }
        }
        if !refused.isEmpty {
            Log.intents.notice("\(refused.count, privacy: .public) program command(s) refused at import: they lack the approval their grant asks for")
        }
        return (refused, later)
    }

    /// One import transaction over one page; `blockedLanes` are the lanes earlier pages of the call left
    /// waiting, `withdrawing` the withdrawal targets and the gate's refusals among the page's rows, which the
    /// transaction drops (tombstone and marker, unless already imported) before it imports anything, and `deferring` the
    /// rows the gate cannot judge yet, which wait.
    private func importPass(
        _ entries: [InboxEntry], blockedLanes: Set<String>, pruning: TombstonePruning, withdrawing: Set<CommandID>, deferring: Set<CommandID> = []
    ) async throws(StoreFailure) -> ImportPass {
        let handlers = handlers
        let build = build
        let trace = TraceID.random()
        let wallNow = wallClock.reading()
        // A person's send or action goes before queued history pages (`WriteUrgency`).
        let urgent = writer.urgency.begin()
        defer { urgent.end() }
        return try await writer.write(.commandImport(trace), context: context.context(on: time)) { txn throws(StoreFailure) in
            var tombstoned = Set(try txn.query(TombstoneQuery.all, NoBindings()))
            for target in withdrawing where !tombstoned.contains(target.bytes) {
                if case .found = try IntentRecords.header(of: IntentID(target), in: txn) {
                    continue
                }
                try txn.execute(TombstoneStatement.insert, target.bytes, effect: .bookkeeping)
                try WithdrawnCommands.mark(target, in: &txn)
                try Self.keepWithdrawn(target, among: entries, in: &txn)
                tombstoned.insert(target.bytes)
                Log.intents.notice("command \(target, privacy: .public) withdrawn before import")
            }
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
                        "command \(id, privacy: .public) is unreadable at \(location.column, privacy: .public); left in the inbox")
                    pass.unreadable.append(id)
                case .readable(let row) where deferring.contains(row.id) && !tombstoned.contains(row.id.bytes):
                    pass.record(.waiting, for: row.id)
                    if case .serial(let lane) = row.lane {
                        pass.blockedLanes.insert(lane)
                    }
                case .readable(let row):
                    let outcome = try Self.importRow(
                        row, tombstoned: tombstoned, blockedLanes: pass.blockedLanes, handlers: handlers, wallNow: wallNow, build: build,
                        in: &txn)
                    pass.record(outcome, for: row.id)
                    if case .waiting = outcome, case .serial(let lane) = row.lane {
                        pass.blockedLanes.insert(lane)
                    }
                }
            }
            return pass
        }.value
    }

    /// Imports one readable row, or reports why it stays in the inbox. Its handler runs with the act's own moment as
    /// `IntentWallTime.reading` when the row carries this build's stamp with a continuous reading (so a bound it creates
    /// or restarts runs from the person's act, not from the import), else with `wallNow`; and with
    /// `IntentWallTime.writtenInOlderVersion` when no stamp or another build's says an older version wrote it (U-A-1).
    private static func importRow(
        _ row: InboxRow, tombstoned: Set<[UInt8]>, blockedLanes: Set<String>, handlers: CommandHandlerRegistry,
        wallNow: BoundReading, build: [UInt8], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RowImport {
        if case .serial(let lane) = row.lane, blockedLanes.contains(lane) {
            return .waiting
        }
        guard !tombstoned.contains(row.id.bytes) else {
            return .alreadyImported
        }
        if row.kind.rawValue == WithdrawCommand.kind.rawValue {
            try txn.execute(TombstoneStatement.insert, row.id.bytes, effect: .bookkeeping)
            if let envelope = try? CommandEnvelope.decode(row.envelope), case .agentAccess = envelope.origin {
                try Self.keep(row, payload: envelope.payload, origin: envelope.origin, in: &txn)
            }
            return .imported
        }
        guard let handler = handlers.handler(for: row.kind, version: row.payloadVersion) else {
            Log.intents.notice(
                "command \(row.id, privacy: .public) of kind \(row.kind.rawValue, privacy: .public) version \(row.payloadVersion.value, privacy: .public) waits for a build that knows it")
            return .waiting
        }
        let envelope: DecodedCommandEnvelope
        do {
            envelope = try CommandEnvelope.decode(row.envelope)
        } catch {
            Log.intents.fault("command \(row.id, privacy: .public) has an undecodable envelope; left in the inbox")
            return .waiting
        }
        let context = ImportedCommandContext(
            id: row.id, origin: envelope.origin, sequence: row.sequence, trace: row.trace)
        do throws(StoreFailure) {
            return try txn.isolated(.account) { txn throws(StoreFailure) -> RowImport in
                let end: ImportEnd
                do throws(CommandHandlingFailure) {
                    let writing = Self.writing(of: row, build: build)
                    let reading = writing.act ?? wallNow
                    let handled = IntentWallTime.$writtenInOlderVersion.withValue(writing.olderVersion) {
                        IntentWallTime.$reading.withValue(reading) { () -> Result<ImportEnd, CommandHandlingFailure> in
                            do throws(CommandHandlingFailure) {
                                return .success(
                                    try handler.box.handle(context: context, payload: envelope.payload, version: row.payloadVersion, in: &txn))
                            } catch {
                                return .failure(error)
                            }
                        }
                    }
                    if writing.olderVersion {
                        Log.intents.notice("command \(row.id, privacy: .public) was written by an older or another build; its act is held")
                    }
                    end = try handled.get()
                } catch {
                    switch error {
                    case .undecodablePayload:
                        Log.intents.fault(
                            "command \(row.id, privacy: .public) has an undecodable payload; left in the inbox")
                        return .waiting
                    case .store(let failure):
                        throw failure
                    }
                }
                try txn.execute(TombstoneStatement.insert, row.id.bytes, effect: .bookkeeping)
                if case .agentAccess = envelope.origin {
                    try Self.keep(row, payload: envelope.payload, origin: envelope.origin, end: end, in: &txn)
                }
                return .imported
            }
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            Log.intents.fault(
                "handler of command \(row.id, privacy: .public) failed: \(cases: error); left in the inbox")
            return .waiting
        }
    }
}

extension CommandImporter {
    /// Keeps the payload and origin of an imported (or withdrawn) agent-access command, which its status and its client
    /// are read from once its intent is gone (`AgentCommands`); the handler already decoded it, so a payload that does
    /// not re-encode is a fault, logged, and leaves the command's later status `unknown`.
    /// A declined import (`ImportEnd.declined`) is kept as the command's end, which its status reads.
    private static func keep(_ row: InboxRow, payload: JSONView, origin: CommandOrigin, end: ImportEnd = .done, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let value: JSONValue
        do throws(JSONDecodingError) {
            value = try payload.value()
        } catch {
            Log.intents.fault("command \(row.id, privacy: .public): its payload could not be kept: \(cases: error)")
            return
        }
        try AgentCommands.record(row.id, kind: row.kind, payload: value, origin: origin, in: &txn)
        if case .declined(let reason) = end {
            try AgentCommands.recordDeclined(row.id, reason: reason, in: &txn)
        }
    }
}

extension CommandImporter {
    /// Keeps the payload and origin of withdrawn command `target` when it is an agent-access command on this page, so
    /// its client still reads its end once the inbox row is gone (CR-W12-109).
    private static func keepWithdrawn(_ target: CommandID, among entries: [InboxEntry], in txn: inout WriteTransaction) throws(StoreFailure) {
        for case .readable(let row) in entries where row.id == target {
            if let envelope = try? CommandEnvelope.decode(row.envelope), case .agentAccess = envelope.origin {
                try keep(row, payload: envelope.payload, origin: envelope.origin, in: &txn)
            }
            return
        }
    }
}

/// How many inbox rows one page of an import call reads: at least one.
package struct ImportPageSize: Sendable, Hashable {
    /// The production page: 256 rows (backbone 4.2).
    package static let standard = ImportPageSize(validated: 256)

    /// The number of rows.
    package let rows: Int

    /// A page of `rows` rows; refused below one row, which could never move past a row.
    package init(_ rows: Int) throws(ImportPageSizeError) {
        guard rows >= 1 else {
            throw .notPositive(rows)
        }
        self.rows = rows
    }

    /// Wraps a count known to be valid.
    private init(validated rows: Int) {
        self.rows = rows
    }
}

/// Why a page size was refused.
package enum ImportPageSizeError: Error, Sendable, Equatable {
    /// A page holds at least one row.
    case notPositive(Int)
}

/// The inbox as the importer uses it; `InboxWriter` is the production conformance, tests wrap it to inject
/// failures (a failing delete, BB-A25).
package protocol CommandInbox: Sendable {
    /// Up to `limit` rows from `position` on, in arrival order.
    func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry]
    /// Deletes imported rows.
    func deleteImported(_ ids: [CommandID]) async throws(StoreFailure)
    /// Every `work.withdrawCommand` row, in arrival order (agent access 7.3).
    func withdrawals() async throws(StoreFailure) -> [InboxEntry]
}

extension CommandInbox {
    /// An inbox that holds no withdrawals (test doubles that page a fixed set of rows).
    package func withdrawals() async throws(StoreFailure) -> [InboxEntry] {
        []
    }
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
/// `.oldest` forwards to `InboxWriter.entries(limit:)` and `.after` to `InboxWriter.entries(after:limit:)`
/// (`WHERE seq > ? ORDER BY seq LIMIT ?`), so a page after the first reads only the rows past the cursor.
/// `seq` is a reusable rowid: once the row holding the largest `seq` is deleted, the next append may reuse
/// that number, so a sequence works only as a cursor within one scan. That is why `importPending` keeps each
/// page's last row in the inbox as the anchor until the next page has been read.
extension InboxWriter: CommandInbox {
    /// The rows from `position` on.
    package func entries(from position: InboxPosition, limit: Int) async throws(StoreFailure) -> [InboxEntry] {
        switch position {
        case .oldest: try await entries(limit: limit)
        case .after(let sequence): try await entries(after: sequence, limit: limit)
        }
    }

    /// The rows of `work.withdrawCommand`.
    package func withdrawals() async throws(StoreFailure) -> [InboxEntry] {
        try await entries(ofKind: InboxCommandKind(WithdrawCommand.kind.rawValue))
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
    var commandID: CommandID {
        switch self {
        case .readable(let row): row.id
        case .unreadable(_, let id, _): id
        }
    }

    /// The position of a readable or unreadable row.
    var sequence: InboxSequence {
        switch self {
        case .readable(let row): row.sequence
        case .unreadable(let sequence, _, _): sequence
        }
    }
}

/// What a row's stamp says of its writing.
struct RowWriting: Sendable, Equatable {
    /// Whether an older or another build wrote it.
    let olderVersion: Bool
    /// The act's own moment on the bound's clock, when the row carries this build's stamp with a continuous reading.
    let act: BoundReading?
}

extension CommandImporter {
    /// What `row`'s stamp says, for an importer of `build`: no stamp (a build before inbox version 2) or another build's is
    /// an older version's; this build's gives the act's moment when it carries the continuous clock.
    static func writing(of row: InboxRow, build: [UInt8]) -> RowWriting {
        guard let stamp = row.stamp, stamp.build == build else {
            return RowWriting(olderVersion: true, act: nil)
        }
        guard let boot = stamp.boot, let continuous = stamp.continuous else {
            return RowWriting(olderVersion: false, act: nil)
        }
        return RowWriting(
            olderVersion: false,
            act: BoundReading(machine: BoundMachineTime(boot: boot, sinceBoot: .milliseconds(continuous)), wall: ServerInstant(milliseconds: stamp.wall)))
    }
}
