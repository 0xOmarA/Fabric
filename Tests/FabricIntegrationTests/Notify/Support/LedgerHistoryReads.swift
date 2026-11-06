import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestTime
import FabricWork
import Foundation

/// What the ledger integration tests read and drive: the ledger's candidates, presented rows and gap work of a room,
/// DC's counts, `NotifyWorkJob` drained as the job runner drains it, and the intent engine that runs the gap fills.
extension LedgerHistoryFixture {
    /// Drains `NotifyWorkJob`: creates the gap-fill intents the ledger marked.
    func runWorkJob() async throws {
        let job = NotifyWorkJob(kinds: kinds)
        while case .chunk(let plan) = try await read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) {
            let output = try await job.compute(plan)
            let now = net.clocks.timeSource.continuousNow
            _ = try await writer.write(.job(NotifyWorkJob.name, .random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
                txn throws(StoreFailure) in try job.commit(output, in: &txn)
            }.value
        }
    }

    /// An intent engine over the fixture's kinds on the coordinator's test clock, running until stopped.
    func startIntents() -> RunningIntents {
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: net.clocks.timeSource, jitter: .none)
        return RunningIntents(engine: engine, task: Task { try await engine.run() })
    }

    /// Drains `NotifyWorkJob` and runs the intent engine until a drain leaves no live gap fill: each round drains the
    /// job, which gives every marked gap its fill, then awaits the outcome of every live fill as a pending wait (it ends
    /// when the fill settles, never after a time), so a fill that never settles is a hang the runner's watchdog names.
    /// Gap work still left after the last round has no fill that could end it; the tests assert there is none.
    func settleGapFills() async throws {
        let running = startIntents()
        do {
            while true {
                try await runWorkJob()
                let fills = try await liveGapFillIDs()
                if fills.isEmpty {
                    break
                }
                for fill in fills {
                    _ = await PendingWaits.shared.awaiting("the notification gap fill \(fill) to settle") { await running.outcome(of: fill) }
                }
            }
        } catch {
            await running.stop()
            throw error
        }
        await running.stop()
    }

    /// The IDs of the live `sync.notificationGapFill` intents.
    func liveGapFillIDs() async throws -> [IntentID] {
        try await read { snapshot throws(StoreFailure) in
            try snapshot.query(LiveIntentIDsOfKind.live, NotificationGapFillKind.id.rawValue).map { bytes throws(StoreFailure) in
                do {
                    return try IntentID(bytes: bytes)
                } catch {
                    throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent_id", defect: .outOfRange))
                }
            }
        }
    }

    /// The live `sync.notificationGapFill` intents.
    func liveGapFills() async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(LiveIntentsOfKind.live, NotificationGapFillKind.id.rawValue) }
    }

    /// Every gap-work row.
    func gapWork() async throws -> [LedgerGapWork] {
        try await read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
    }

    /// The gap-work rows of `room`.
    func gapWork(of room: RoomId) async throws -> [LedgerGapWork] {
        let nid = try await read { snapshot throws(StoreFailure) in try snapshot.query(RoomNidQuery.byId, room.rawValue).first }
        return try await gapWork().filter { $0.room.value == nid }
    }

    /// The candidate states of `room`'s events, by event ID (an event with two candidates lists both).
    func candidates(of room: RoomId) async throws -> [String: [CandidateState]] {
        try await read { snapshot throws(StoreFailure) in
            var states: [String: [CandidateState]] = [:]
            for candidate in try LedgerInspection.candidates(of: room, in: snapshot) {
                guard let event = candidate.event, let id = try snapshot.query(EventIdQuery.byNid, event.value).first else {
                    continue
                }
                states[id, default: []].append(candidate.state)
            }
            return states
        }
    }

    /// The event IDs of `room`'s presented rows that present one event, one entry per row.
    func presentedEvents(of room: RoomId) async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in
            guard let nid = try snapshot.query(RoomNidQuery.byId, room.rawValue).first else {
                return []
            }
            var events: [String] = []
            for row in try LedgerInspection.presented(in: snapshot) {
                guard case .event(let subjectRoom, let event) = try? row.identifier.parts.subject, subjectRoom.value == nid,
                    let id = try snapshot.query(EventIdQuery.byNid, event.value).first
                else {
                    continue
                }
                events.append(id)
            }
            return events
        }
    }

    /// The room's unread counts as notify and highlight, empty when uncounted.
    func counts(of room: RoomId) async throws -> [Int] {
        let me = alice
        let reading = try await read { snapshot throws(StoreFailure) in try UnreadRead.counts(of: room, account: me, in: snapshot) }
        guard case .counted(let counts) = reading else {
            return []
        }
        return [counts.total.notify.value, counts.total.highlight.value]
    }
}

/// An intent engine running in a task.
struct RunningIntents: Sendable {
    /// The engine.
    let engine: IntentEngine
    /// Its task.
    let task: Task<Void, any Error>

    /// The outcome of `intent`, once it settles.
    func outcome(of intent: IntentID) async -> IntentOutcome {
        await engine.handle(for: intent).outcome()
    }

    /// Stops the engine.
    func stop() async {
        task.cancel()
        _ = await task.result
    }
}

/// The IDs of the live intents of one kind.
enum LiveIntentIDsOfKind: StoreQuery {
    /// Pending or awaiting observation, as `LiveIntentsOfKind.live` counts them.
    case live

    /// The kind.
    typealias Bindings = String
    /// The intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ?1 AND state IN (1, 2) ORDER BY created_commit, intent_id" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Reads a room's numeric ID.
enum RoomNidQuery: StoreQuery {
    /// By room ID.
    case byId

    /// The room ID.
    typealias Bindings = String
    /// The numeric ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT room_nid FROM room_ref WHERE room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads an event's ID.
enum EventIdQuery: StoreQuery {
    /// By numeric ID.
    case byNid

    /// The numeric ID.
    typealias Bindings = Int64
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT event_id FROM event_ref WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
