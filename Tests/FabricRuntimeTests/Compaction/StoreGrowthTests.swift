import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// DC 16's bounded growth (attack R1-P13, backbone 9.1 "Store budget"): with eviction on, a day of encrypted traffic
/// leaves the store no bigger than the day before, so no number of days outgrows the budget.
///
/// The days run at the store level through the production writers of `CompactionStore` (sync batches merged at the live
/// end with their page boundaries, a Megolm session delivered and every event decrypted by EI's `CryptoIngest`, the
/// account's read receipt at the newest event) and the jobs an owner drains after its commits: the runtime's
/// `compaction` job over its real participants and PN's `notify.prune`, in a `JobDrain` on a manual clock without
/// jitter. Growth is read as exact row counts of every table (docs/TESTING.md rule 3), never as bytes.
@Suite(.scratchDirectory)
struct StoreGrowthTests {
    /// The rows a day adds for good, and nothing else: the day's one Megolm session (EI keeps inbound sessions for
    /// good) and that session's pending-evidence mark (its key came from a backup, and its upgrade waits for Alice's
    /// device list, which this store never fetches: one mark per session, as the session row itself).
    static let dailyGrowth: [String: Int64] = ["inbound_megolm": 1, "job_mark e2ee.pendingEvidence.1": 1]

    /// One encrypted room receives 10 messages a day in two sync pages of 5, each day's under a new Megolm session; the
    /// newest 3 events are kept (the newest page of 5 stays), the budget is one byte, a compaction run starts every day (the period lowered to one
    /// commit), and `notify.prune` keeps one commit's candidates and one decision (its windows lowered as the job allows
    /// tests to). After 3 settling days, each of 7 more days changes no table's row count but the day's session and its
    /// mark (`dailyGrowth`): events, interning, decrypted payloads, the replay guard, notification candidates and
    /// presented rows, search, timeline items, page boundaries and every other job's marks all settle at what the kept
    /// page needs. In particular the `event_ref` rows of evicted events that a notification candidate still named when
    /// they went are released once the candidate is pruned (interning residue, DC 16). Every day's drain finishes a
    /// compaction run and discards no chunk as stale, so no failure was waiting out a backoff, and nothing sleeps on
    /// the drain's clock. Zero growth of a periodic day bounds any number of days; one row kept per day by eviction
    /// shows as a delta of one.
    @Test func storeGrowthPerDayIsZeroOnceEvictionSettles() async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "growth", spacing: CompactionStore.spacing(5))
        let traffic = try await DailyTraffic.start(on: store)
        let settling = try await traffic.run(days: 0..<3)

        // Act
        let measured = try await traffic.run(days: 3..<10)

        // Assert
        let changes = measured.map { $0.changedTables(since: settling.last?.census ?? [:]) }
        let growth = zip(measured.dropFirst(), measured).map { $0.changedTables(since: $1.census) }
        #expect(settling.allSatisfy { $0.drainedCleanly })
        #expect(measured.allSatisfy { $0.drainedCleanly }, "\(measured.map(\.report))")
        #expect(changes.first == Self.dailyGrowth)
        #expect(growth.allSatisfy { $0 == Self.dailyGrowth }, "\(growth)")
        #expect(measured.last?.census["event"] == settling.last?.census["event"])
        #expect(measured.last?.census["decrypted_event"] == 5)
        #expect(measured.last?.census["megolm_index_use"] == 5)
        #expect(traffic.time.sleeperCount == 0)
        await store.release()
    }
}

/// The days of one encrypted room's traffic and the owner's drain after each, on one store.
struct DailyTraffic: Sendable {
    /// The store.
    let store: CompactionStore
    /// The room.
    let room: RoomId
    /// The drain's clock, which moves a day per day.
    let time: ManualTimeSource
    /// The owner's drain of `compaction` and `notify.prune`.
    let drain: JobDrain
    /// The compaction job the drain runs.
    let job: CompactionJob

    /// Messages a day: two sync pages of the store's spacing.
    static let messagesPerDay = 10

    /// Joins the encrypted room and builds the drain: every room evictable, the newest 3 events kept, a one-byte budget
    /// and a run due after every commit.
    static func start(on store: CompactionStore) async throws -> DailyTraffic {
        let room = try RoomId("!daily:example.org")
        try await store.join(room)
        try await store.markEncrypted(room)
        let job = store.job(policy: CompactionStore.policy(budget: 1, kept: 3, periodCommits: 1))
        let time = ManualTimeSource()
        var jobs = DeferredJobRegistry()
        try jobs.register(job)
        try jobs.register(NotifyPruneJob(retainedDecisions: 1, retainedCommits: 1))
        let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .agent, time: time.timeSource, jitter: .none)
        return DailyTraffic(store: store, room: room, time: time, drain: drain, job: job)
    }

    /// Runs `days`: each day's messages, the read receipt at the newest, the end of the notification gap fill, the
    /// drain, the census, and a day on the drain's clock.
    func run(days: Range<Int>) async throws -> [TrafficDay] {
        var results: [TrafficDay] = []
        for day in days {
            let newest = try await DayTraffic.messages(
                Self.messagesPerDay, prefix: "d\(day)", in: room, at: DayTraffic.timestamp(day: day), store: store)
            try await store.read(upTo: newest, in: room)
            try await store.endGapWork()
            let before = try await store.read { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot) }
            let report = try await drain.drainAvailable()
            let after = try await store.read { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot) }
            results.append(
                TrafficDay(
                    day: day, report: report, runFinished: after.lastRunCommit > before.lastRunCommit,
                    census: try TableCensus.read(store.store.paths.store)))
            await time.advance(by: .seconds(86_400))
        }
        return results
    }
}

/// What one simulated day left.
struct TrafficDay: Sendable {
    /// The day's index.
    let day: Int
    /// What the day's drain did.
    let report: DrainReport
    /// Whether a compaction run finished in the drain (its record moved on).
    let runFinished: Bool
    /// Rows per table after the drain.
    let census: [String: Int64]

    /// The drain committed compaction chunks, discarded none as stale, and finished the run: a failed chunk would have
    /// left the run unfinished, waiting out a backoff.
    var drainedCleanly: Bool {
        report.chunks.contains(CompactionJob.name) && report.staleChunks.isEmpty && runFinished
    }

    /// The tables whose row count differs from `earlier`, with the difference.
    func changedTables(since earlier: [String: Int64]) -> [String: Int64] {
        Set(census.keys).union(earlier.keys).reduce(into: [:]) { changes, table in
            let delta = (census[table] ?? 0) - (earlier[table] ?? 0)
            if delta != 0 {
                changes[table] = delta
            }
        }
    }
}

/// The row count of every table of a store file: each ordinary table, and each virtual table through its own rows
/// rather than its shadow tables, whose layout (segments, merges) is the virtual table's business. `job_mark` is
/// counted per job (`job_mark <job>`), because each job's marks are a list of their own.
enum TableCensus {
    /// Rows per table of the store at `url`, read on one connection of its own.
    static func read(_ url: URL) throws -> [String: Int64] {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let listing = try connection.prepareUncached(
            "SELECT name, sql LIKE 'CREATE VIRTUAL TABLE%' FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
        var tables: [String] = []
        var virtual: [String] = []
        while try listing.step() == .row {
            guard case .text(let name) = listing.column(at: 0), case .integer(let isVirtual) = listing.column(at: 1) else {
                throw RawFileError.noInteger("sqlite_schema")
            }
            tables.append(name)
            if isVirtual == 1 {
                virtual.append(name)
            }
        }
        let shadows = tables.filter { table in virtual.contains { table.hasPrefix($0 + "_") } }
        var counts: [String: Int64] = [:]
        for table in tables where !shadows.contains(table) {
            let count = try connection.prepareUncached("SELECT count(*) FROM \"\(table)\"")
            guard try count.step() == .row, case .integer(let rows) = count.column(at: 0) else {
                throw RawFileError.noInteger(table)
            }
            counts[table] = rows
        }
        counts["job_mark"] = nil
        let marks = try connection.prepareUncached("SELECT job, count(*) FROM job_mark GROUP BY job")
        while try marks.step() == .row {
            guard case .text(let job) = marks.column(at: 0), case .integer(let rows) = marks.column(at: 1) else {
                throw RawFileError.noInteger("job_mark")
            }
            counts["job_mark \(job)"] = rows
        }
        return counts
    }
}

/// A day's traffic, written through `CompactionStore`'s production writers.
enum DayTraffic {
    /// The first day's homeserver time, in milliseconds.
    static let start: Int64 = 1_700_000_000_000

    /// The server timestamp of `day`'s first message.
    static func timestamp(day: Int) -> Int64 {
        start + Int64(day) * 86_400_000
    }

    /// Places `count` messages from Alice, encrypted with one new Megolm session whose inbound copy is delivered first,
    /// in sync batches at the live end, and decrypts them; returns the newest event's ID.
    static func messages(_ count: Int, prefix: String, in room: RoomId, at first: Int64, store: CompactionStore) async throws -> EventId {
        let initial = try Megolm.newOutbound()
        var session = initial
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        var events: [TestEvent] = []
        for index in 0..<count {
            let payload: JSONValue = [
                "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(body(prefix, index))], "room_id": room.jsonValue(),
            ]
            let encryption = try Megolm.encrypt(session, payload.encoded())
            session = encryption.successor
            let content = EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: sessionId)))
            events.append(
                TestEvent(
                    id: "$\(prefix)-\(index)", sender: CompactionStore.alice, type: "m.room.encrypted",
                    content: String(decoding: content.jsonValue().encoded(), as: UTF8.self), timestamp: first + Int64(index)))
        }
        try await deliver(initial, to: room, store: store)
        try await store.syncBatches(events, prefix: prefix, in: room)
        try await decrypt(events, in: room, at: first, store: store)
        return try EventId("$\(prefix)-\(count - 1)")
    }

    /// A message body of about a hundred characters, with words the search index tokenises.
    static func body(_ prefix: String, _ index: Int) -> String {
        "Message \(index) of \(prefix): the community talks about releases, builds, reviews, meetings and the weather today."
    }

    /// Delivers the inbound copy of `session` at index 0, as a room key from a backup.
    static func deliver(_ session: MegolmOutboundState, to room: RoomId, store: CompactionStore) async throws {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let secrets = try OlmAccountSecrets.generate()
        let version = try BackupVersion("1")
        let decryption = store.crypto.decryption
        try await store.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: secrets.identityKey.publicKey, user: try txn.intern(CompactionStore.alice), claimedEd25519: secrets.signingKey.publicKey)
            _ = try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)], in: &txn)
        }
    }

    /// Decrypts the stored `events` with `CryptoIngest`.
    static func decrypt(_ events: [TestEvent], in room: RoomId, at first: Int64, store: CompactionStore) async throws {
        let crypto = store.crypto
        let ids = try events.map { try EventId($0.id) }
        let contents = try events.map { try EncryptedEventContent(json: try JSONDocument.parse(Array($0.content.utf8)).root) }
        try await store.write { txn throws(StoreFailure) in
            var refs: [EncryptedEventRef] = []
            for (id, content) in zip(ids, contents) {
                guard case .interned(let reference) = try txn.lookup(id) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an encrypted event of the day is not stored"))
                }
                refs.append(
                    EncryptedEventRef(
                        nid: reference.nid, id: id, sender: CompactionStore.alice, originServerTimestamp: ServerInstant(milliseconds: first),
                        content: content))
            }
            _ = try crypto.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
        }
    }
}

