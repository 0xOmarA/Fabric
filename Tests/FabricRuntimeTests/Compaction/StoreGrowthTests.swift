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
    /// good), that session's pending-evidence mark (its key came from a backup, and its upgrade waits for Alice's
    /// device list, which this store never fetches: one mark per session, as the session row itself), and one
    /// `search_kept` row per message the day's drain evicts, a day's worth once settled (DC 3.6: the search record
    /// outlives its event, and the store's word on it is about 45 bytes).
    static let dailyGrowth: [String: Int64] = [
        "inbound_megolm": 1, "job_mark e2ee.pendingEvidence.1": 1, "search_kept": Int64(DailyTraffic.messagesPerDay),
    ]

    /// One encrypted room receives 3 messages a day in two sync pages (2 and 1), each day's under a new Megolm session
    /// whose key arrives with them; the newest event is kept (its page of 1 stays, so each day's drain evicts the day's
    /// older page while its notification candidates still name it, and the day before's last one), the budget is one byte, a compaction run starts every
    /// day (the period lowered to one commit), and `notify.prune` keeps one commit's candidates and one decision (its
    /// windows lowered as the job allows tests to). After 2 settling days, each of 2 more days changes no table's row
    /// count but the day's session and its mark (`dailyGrowth`): events, interning, decrypted payloads, the replay
    /// guard, notification candidates and presented rows, search, timeline items, page boundaries and every other
    /// job's marks all settle at what the kept page needs. In particular the `event_ref` rows of evicted events that a
    /// notification candidate still named when they went are released once the candidate is pruned (interning residue,
    /// DC 16). Every day's drain finishes a compaction run and discards no chunk as stale, so no failure was waiting
    /// out a backoff, and nothing sleeps on the drain's clock. Zero growth of a periodic day bounds any number of days;
    /// one row kept per day by eviction shows as a delta of one, and each evicted message's `search_kept` row is the
    /// only row eviction itself leaves.
    @Test func storeGrowthPerDayIsZeroOnceEvictionSettles() async throws {
        // Arrange
        let store = try await CompactionStore.make(named: "growth", spacing: CompactionStore.spacing(2))
        let traffic = try await DailyTraffic.start(on: store)
        let settling = try await traffic.run(days: 0..<2)

        // Act
        let measured = try await traffic.run(days: 2..<4)

        // Assert
        let changes = measured.map { $0.changedTables(since: settling.last?.census ?? [:]) }
        let growth = zip(measured.dropFirst(), measured).map { $0.changedTables(since: $1.census) }
        #expect(settling.allSatisfy { $0.drainedCleanly })
        #expect(measured.allSatisfy { $0.drainedCleanly }, "\(measured.map(\.report))")
        #expect(changes.first == Self.dailyGrowth)
        #expect(growth.allSatisfy { $0 == Self.dailyGrowth }, "\(growth)")
        #expect(measured.last?.census["event"] == settling.last?.census["event"])
        #expect(measured.last?.census["decrypted_event"] == 1)
        #expect(measured.last?.census["megolm_index_use"] == 1)
        #expect(traffic.time.sleeperCount == 0)
        await store.release()
    }
}

/// The days of one encrypted room's traffic and the owner's drain after each, on one store.
struct DailyTraffic {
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
    /// Alice's device keys, which every day's session names as its sender.
    let sender: OlmAccountSecrets
    /// The census of the store's tables, on a connection of its own.
    let census: TableCensus

    /// Messages a day: a sync page of the store's spacing and one more.
    static let messagesPerDay = 3

    /// Joins the encrypted room and builds the drain: every room evictable, the newest event kept, a one-byte budget
    /// and a run due after every commit.
    static func start(on store: CompactionStore) async throws -> DailyTraffic {
        let room = try RoomId("!daily:example.org")
        try await store.join(room)
        try await store.markEncrypted(room)
        let job = store.job(policy: CompactionStore.policy(budget: 1, kept: 1, periodCommits: 1))
        let time = ManualTimeSource()
        var jobs = DeferredJobRegistry()
        try jobs.register(job)
        try jobs.register(NotifyPruneJob(retainedDecisions: 1, retainedCommits: 1))
        let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .agent, time: time.timeSource, jitter: .none)
        return DailyTraffic(
            store: store, room: room, time: time, drain: drain, job: job, sender: try OlmAccountSecrets.generate(),
            census: try TableCensus(store.store.paths.store))
    }

    /// Runs `days`: each day's messages, the read receipt at the newest, the drain, the census, and a day on the
    /// drain's clock. The first day also ends the notification gap fill its first sync batch opened (PN 1.7.7); no
    /// later batch is limited, so no later day opens one.
    func run(days: Range<Int>) async throws -> [TrafficDay] {
        var results: [TrafficDay] = []
        for day in days {
            let newest = try await DayTraffic.messages(
                Self.messagesPerDay, prefix: "d\(day)", in: room, at: DayTraffic.timestamp(day: day), sender: sender, store: store)
            try await store.read(upTo: newest, in: room)
            if day == 0 {
                try await store.endGapWork()
            }
            let before = try await store.read { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot) }
            let report = try await drain.drainAvailable()
            let after = try await store.read { snapshot throws(StoreFailure) in try CompactionRecord.read(in: snapshot) }
            results.append(
                TrafficDay(
                    day: day, report: report, runFinished: after.lastRunCommit > before.lastRunCommit,
                    census: try census.read()))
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
/// counted per job (`job_mark <job>`), because each job's marks are a list of their own. One connection of its own
/// reads every census, and the tables are listed once: no step of the days changes the schema.
final class TableCensus {
    /// The connection.
    private let connection: SQLiteConnection
    /// The tables counted.
    private let tables: [String]

    /// A census of the store at `url`.
    init(_ url: URL) throws {
        connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        let listing = try connection.prepareUncached(
            "SELECT name, sql LIKE 'CREATE VIRTUAL TABLE%' FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
        var all: [String] = []
        var virtual: [String] = []
        while try listing.step() == .row {
            guard case .text(let name) = listing.column(at: 0), case .integer(let isVirtual) = listing.column(at: 1) else {
                throw RawFileError.noInteger("sqlite_schema")
            }
            all.append(name)
            if isVirtual == 1 {
                virtual.append(name)
            }
        }
        tables = all.filter { table in table != "job_mark" && !virtual.contains { table.hasPrefix($0 + "_") } }
    }

    deinit {
        connection.close()
    }

    /// Rows per table now.
    func read() throws -> [String: Int64] {
        var counts: [String: Int64] = [:]
        for table in tables {
            counts[table] = try count("SELECT count(*) FROM \"\(table)\"", of: table)
        }
        let marks = try connection.prepareUncached("SELECT job, count(*) FROM job_mark GROUP BY job")
        while try marks.step() == .row {
            guard case .text(let job) = marks.column(at: 0), case .integer(let rows) = marks.column(at: 1) else {
                throw RawFileError.noInteger("job_mark")
            }
            counts["job_mark \(job)"] = rows
        }
        return counts
    }

    /// The one integer `sql` reads.
    private func count(_ sql: String, of table: String) throws -> Int64 {
        let statement = try connection.prepareUncached(sql)
        guard try statement.step() == .row, case .integer(let rows) = statement.column(at: 0) else {
            throw RawFileError.noInteger(table)
        }
        return rows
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

    /// Places `count` messages from Alice, encrypted with one new Megolm session, in sync batches at the live end, then
    /// delivers the session's inbound copy and decrypts them in one transaction; returns the newest event's ID.
    static func messages(
        _ count: Int, prefix: String, in room: RoomId, at first: Int64, sender: OlmAccountSecrets, store: CompactionStore
    ) async throws -> EventId {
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
        try await store.syncBatches(events, prefix: prefix, in: room)
        try await deliverAndDecrypt(initial, events, in: room, at: first, sender: sender, store: store)
        return try EventId("$\(prefix)-\(count - 1)")
    }

    /// A message body of about a hundred characters, with words the search index tokenises.
    static func body(_ prefix: String, _ index: Int) -> String {
        "Message \(index) of \(prefix): the community talks about releases, builds, reviews, meetings and the weather today."
    }

    /// In one transaction: delivers the inbound copy of `session` at index 0 from `secrets`' device, as a room key from
    /// a backup, then decrypts the stored `events` with `CryptoIngest`.
    static func deliverAndDecrypt(
        _ session: MegolmOutboundState, _ events: [TestEvent], in room: RoomId, at first: Int64, sender secrets: OlmAccountSecrets,
        store: CompactionStore
    ) async throws {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let version = try BackupVersion("1")
        let crypto = store.crypto
        let ids = try events.map { try EventId($0.id) }
        let contents = try events.map { try EncryptedEventContent(json: try JSONDocument.parse(Array($0.content.utf8)).root) }
        try await store.write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: secrets.identityKey.publicKey, user: try txn.intern(CompactionStore.alice), claimedEd25519: secrets.signingKey.publicKey)
            _ = try crypto.decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)], in: &txn)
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
