import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 16 and backbone 2.2 for the compaction job: every chunk is one transaction, so a crash at any point of a run
/// leaves the whole chunk or none of it, and the next owner's run finishes the work to the same store.
@Suite(.scratchDirectory)
struct CompactionCrashTests {
    /// The run's rules: the newest 100 kept, every room evictable, a 1-byte budget, 120 rows per chunk, negative fetch
    /// records pruned after 10 commits.
    static let policy = CompactionPolicy(
        keptNewestEvents: 100, evictableRooms: .every, budget: .fixed(try! StoreBytes(1)), periodCommits: 20_000, eventsPerChunk: 200,
        rowsPerChunk: 120, negativeFetchCommits: 10)

    /// A store with a room of 700 read messages (three eviction chunks), a forgotten room of 300 messages (three
    /// deletion chunks and two of structure) and stale negative fetch records is compacted once without a crash: the
    /// reference. Then, for every chunk k of that run, a copy of the store crashes in chunk k (its writes are made and the
    /// transaction never commits, as when the process dies before `COMMIT`; the job's memory goes with the process):
    /// right after the crash no kept event, state event or record is missing, and a new job's run then leaves exactly the
    /// reference's store.
    @Test func crashAtEveryCompactionChunkLosesNothing() async throws {
        // Arrange
        let reference = try await Self.seeded()
        let referenceOutcomes = try await reference.store.drain(reference.store.job(policy: Self.policy))
        let expected = try await Fingerprint.of(reference)
        await reference.store.release()
        let chunkCount = referenceOutcomes.count

        // Act
        var afterCrash: [CrashCheck] = []
        var resumed: [Fingerprint] = []
        for crashing in 0..<chunkCount {
            let seeded = try await Self.seeded()
            let job = seeded.store.job(policy: Self.policy)
            try await Self.run(job, chunks: crashing, in: seeded.store)
            let crashed = try await Self.crash(job, in: seeded.store)
            afterCrash.append(try await CrashCheck.of(seeded, crashed: crashed, expected: expected))
            try await seeded.store.drain(seeded.store.job(policy: Self.policy))
            resumed.append(try await Fingerprint.of(seeded))
            await seeded.store.release()
        }
        let everyChunkCrashed = afterCrash.allSatisfy { $0.crashed }
        let nothingLost = afterCrash.allSatisfy { $0.nothingLost }
        let everyResumeMatches = resumed.allSatisfy { $0 == expected }

        // Assert
        #expect(chunkCount >= 8)
        #expect(everyChunkCrashed)
        #expect(nothingLost, "\(afterCrash)")
        #expect(everyResumeMatches, "\(resumed)")
    }

    /// A seeded store with its rooms.
    struct Seeded: Sendable {
        /// The store.
        let store: CompactionStore
        /// The room whose history is evicted.
        let history: RoomId
        /// The forgotten room.
        let forgotten: RoomId
    }

    /// Seeds a fresh store.
    static func seeded() async throws -> Seeded {
        let store = try await CompactionStore.make()
        let history = try RoomId("!history:example.org")
        let forgotten = try RoomId("!forgotten:example.org")
        try await store.join(history)
        try await store.join(forgotten)
        let events = try await store.history(700, prefix: "c", in: history)
        try await store.history(300, prefix: "f", in: forgotten)
        try await store.read(upTo: events[699], in: history)
        for index in 0..<5 {
            try await store.recordFetch(of: try EventId("$missing\(index)"), in: history, outcome: .notFound, atCommit: 1)
        }
        try await store.endGapWork()
        try await store.forget(forgotten)
        return Seeded(store: store, history: history, forgotten: forgotten)
    }

    /// Commits `chunks` chunks of `job`.
    static func run(_ job: CompactionJob, chunks: Int, in store: CompactionStore) async throws {
        for _ in 0..<chunks {
            let planning = try await store.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                return
            }
            let output = try await job.compute(plan)
            _ = try await store.writer.write(.job(CompactionJob.name, TraceID.random()), context: CompactionStore.context) { txn throws(StoreFailure) in
                try job.commit(output, in: &txn)
            }
        }
    }

    /// Runs the next chunk's writes and dies before its commit; returns whether there was a chunk to crash in.
    static func crash(_ job: CompactionJob, in store: CompactionStore) async throws -> Bool {
        let planning = try await store.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planning else {
            return false
        }
        let output = try await job.compute(plan)
        do {
            _ = try await store.writer.write(.job(CompactionJob.name, TraceID.random()), context: CompactionStore.context) { txn throws(StoreFailure) in
                _ = try job.commit(output, in: &txn)
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the process died before COMMIT"))
            }
        } catch {
            return true
        }
        return false
    }
}

/// What the compacted store holds.
struct Fingerprint: Sendable, Equatable, CustomStringConvertible {
    /// The history room's main sequence: its event IDs, and `gap` for each gap.
    let main: [String]
    /// Messages, state events and items left of the forgotten room.
    let forgotten: [Int64]
    /// Whole-store counts: events, references, search rows, relations, boundaries, fetch records.
    let counts: [Int64]
    /// Rows left without their event.
    let orphans: Int64

    /// The fingerprint of `seeded`'s store.
    static func of(_ seeded: CompactionCrashTests.Seeded) async throws -> Fingerprint {
        let store = seeded.store
        var counts: [Int64] = []
        for probe in [CountProbe.events, .eventReferences, .searchRows, .relations, .boundaries, .fetchRecords] {
            counts.append(try await store.count(probe))
        }
        return Fingerprint(
            main: try await store.main(of: seeded.history).map { $0.event ?? "gap" },
            forgotten: [
                try await store.count(.messages, in: seeded.forgotten), try await store.count(.stateEvents, in: seeded.forgotten),
                try await store.count(.items, in: seeded.forgotten),
            ],
            counts: counts, orphans: try await store.count(.orphanSearchRows) + store.count(.orphanDerivedRows))
    }

    /// A short form for failure messages.
    var description: String {
        "main \(main.count) (\(main.prefix(2))) forgotten \(forgotten) counts \(counts) orphans \(orphans)"
    }
}

/// The store right after a crash.
struct CrashCheck: Sendable, CustomStringConvertible {
    /// Whether a chunk was running when the process died.
    let crashed: Bool
    /// Whether every event the reference keeps is still in the history room, the forgotten room still has its state,
    /// and no row lost its event.
    let nothingLost: Bool
    /// What was found.
    let found: String

    /// The check of `seeded`'s store against `expected`.
    static func of(_ seeded: CompactionCrashTests.Seeded, crashed: Bool, expected: Fingerprint) async throws -> CrashCheck {
        let store = seeded.store
        let main = Set(try await store.main(of: seeded.history).compactMap(\.event))
        let keptByReference = Set(expected.main.filter { $0 != "gap" })
        let state = try await store.count(.stateEvents, in: seeded.forgotten)
        let orphans = try await store.count(.orphanSearchRows) + store.count(.orphanDerivedRows)
        return CrashCheck(
            crashed: crashed, nothingLost: keptByReference.isSubset(of: main) && state == expected.forgotten[1] && orphans == 0,
            found: "main \(main.count) state \(state) orphans \(orphans)")
    }

    /// The finding.
    var description: String { found }
}
