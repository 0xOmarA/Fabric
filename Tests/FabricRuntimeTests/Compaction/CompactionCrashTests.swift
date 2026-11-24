import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// DC 16 and backbone 2.2 for the compaction job: every chunk is one transaction, so a crash at any point of a run
/// leaves the whole chunk or none of it, and the next owner's run finishes the work to the same store.
@Suite(.scratchDirectory)
struct CompactionCrashTests {
    /// The run's rules: a 1-byte budget (nothing is evicted however far past it the store is), a run due at every
    /// commit (so the next owner after a crash always runs the job, whichever phase the dead run reached), chunks of at
    /// most 12 rows, negative fetch records pruned after 10 commits.
    static let policy = CompactionPolicy(budget: .fixed(try! StoreBytes(1)), periodCommits: 1, rowsPerChunk: 12, negativeFetchCommits: 10)

    /// The seeded store and its uninterrupted run, built once per test process and cloned by every case.
    static let seeded = ProcessOnce { try await CompactionSeed.build(policy: policy) }

    /// One case of the crash matrix over a store with a room of 20 read messages in pages of 5 (kept whole), a forgotten room of 30 messages in one sync batch (its events in three chunks of 12 rows, so a case
    /// kills between two of them and the next run, without the dead run's scan, finishes a half-deleted room; then its
    /// items and structure) and stale negative fetch records, seeded once per process; its uninterrupted run, one chunk
    /// at a time, is the reference. A crash world over a clone of the seed runs the compaction job and kills its owner
    /// in chunk `k` before its commit (`compaction.chunk(k)`) or right after chunk `k`'s commit (`store.afterCommit`,
    /// the run's memory gone with the process while the chunk is in the store); the cases cover both for every chunk of
    /// the run. The next owner finds exactly the reference's store before chunk `k`, or after it, and its new run
    /// leaves exactly the reference's final store.
    @Test(arguments: CompactionCrash.all)
    func crashAtEveryCompactionChunkLosesNothing(_ crash: CompactionCrash) async throws {
        // Arrange
        let seed = try await Self.seeded.value()
        let world = try CrashWorld(root: try seed.clone(into: TestScratch.newFolder(named: "world")))

        // Act
        let killed = try await world.run(rules: [crash.rule]) { process async throws in
            let store = try await CompactionStore.open(at: process.incarnation.root, checkpoints: .manual)
            process.onEnd { await store.release() }
            try await store.drain(store.job(policy: Self.policy))
        }
        let recovered = try await world.run { process async throws -> CompactionRecovery in
            let store = try await CompactionStore.open(at: process.incarnation.root, checkpoints: .manual)
            process.onEnd { await store.release() }
            let left = try await Fingerprint.of(store)
            try await store.drain(store.job(policy: Self.policy))
            return CompactionRecovery(left: left, resumed: try await Fingerprint.of(store))
        }

        // Assert
        try #require(seed.stages.count == CompactionCrash.chunks + 1, "the reference run took \(seed.stages.count - 1) chunks")
        let recovery = try recovered.outcome.get()
        #expect(seed.stages.allSatisfy { $0.orphans == 0 })
        #expect(seed.forgottenDeletionChunks >= 3)
        #expect(killed.end.text == crash.boundary)
        #expect(recovered.end == .survived)
        #expect(recovery.left == seed.stages[crash.committedBeforeDeath])
        #expect(recovery.resumed == seed.stages.last)
    }
}

/// Where one case kills the owner.
struct CompactionCrash: Sendable, CustomTestStringConvertible {
    /// The chunks of the reference run.
    static let chunks = 17

    /// Both deaths at every chunk of the reference run.
    static let all = (0..<chunks).flatMap { [CompactionCrash(chunk: $0, death: .beforeCommit), CompactionCrash(chunk: $0, death: .afterCommit)] }

    /// The chunk, counting from 0.
    let chunk: Int
    /// Before or after its commit.
    let death: CommitDeath

    /// The scope rule that kills there: the job's own point for the chunk, or the chunk's commit, the run's
    /// `chunk + 1`-th.
    var rule: CrashScopeRule {
        switch death {
        case .beforeCommit: CrashScopeRule(name: "compaction.chunk", match: .index(chunk), action: .halt)
        case .afterCommit: CrashScopeRule(name: "store.afterCommit", match: .occurrence(chunk + 1), action: .halt)
        }
    }

    /// The boundary the owner dies at, as a crash world names it.
    var boundary: String {
        switch death {
        case .beforeCommit: "compaction.chunk(\(chunk))#\(chunk + 1)"
        case .afterCommit: "store.afterCommit#\(chunk + 1)"
        }
    }

    /// The chunks in the store when the owner died.
    var committedBeforeDeath: Int {
        switch death {
        case .beforeCommit: chunk
        case .afterCommit: chunk + 1
        }
    }

    /// The case as the test run names it.
    var testDescription: String {
        "chunk \(chunk) \(death)"
    }
}

/// Whether an owner dies before or after a chunk's commit.
enum CommitDeath: Sendable, CustomStringConvertible {
    /// Inside the chunk's transaction, before `COMMIT`.
    case beforeCommit
    /// Right after `COMMIT`, before the job's memory moves on.
    case afterCommit

    /// The death as a case names it.
    var description: String {
        switch self {
        case .beforeCommit: "before its commit"
        case .afterCommit: "after its commit"
        }
    }
}

/// The seeded store of the crash matrix and its uninterrupted run.
struct CompactionSeed: Sendable {
    /// The room whose history is evicted.
    static let history = try! RoomId("!history:example.org")
    /// The forgotten room.
    static let forgotten = try! RoomId("!forgotten:example.org")

    /// The closed seeded store's folder, in the process's scratch folder; never opened after seeding.
    let folder: URL
    /// The store as the uninterrupted run leaves it after each of its chunks, the seeded store first.
    let stages: [Fingerprint]

    /// The chunks of the uninterrupted run that deleted messages of the forgotten room.
    var forgottenDeletionChunks: Int {
        zip(stages, stages.dropFirst()).count { older, newer in newer.forgotten[0] < older.forgotten[0] }
    }

    /// A clone of the seeded store in `folder`, which the world then owns.
    func clone(into folder: URL) throws -> URL {
        let root = folder.appending(path: "store", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: self.folder, to: root)
        return root
    }

    /// Seeds the store in a folder of the process's scratch folder, then runs the job under `policy` on a clone of it
    /// one chunk at a time, fingerprinting the store after each.
    static func build(policy: CompactionPolicy) async throws -> CompactionSeed {
        let folder = try TestScratch.processFolder().appending(path: "compaction-crash-\(UUID().uuidString)", directoryHint: .isDirectory)
        let seed = folder.appending(path: "seed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try await seedStore(at: seed)
        let reference = folder.appending(path: "reference", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: reference, withIntermediateDirectories: false)
        let store = try await CompactionStore.open(at: try CompactionSeed(folder: seed, stages: []).clone(into: reference))
        let job = store.job(policy: policy)
        var stages = [try await Fingerprint.of(store)]
        while try await store.step(job) {
            stages.append(try await Fingerprint.of(store))
        }
        await store.release()
        return CompactionSeed(folder: seed, stages: stages)
    }

    /// Joins both rooms, places 20 messages in pages of 5 in the history room read to the newest and 30 in one sync
    /// batch in the forgotten one (its pages do not matter, and each batch costs the seed a commit through every
    /// projection), records two negative fetches, ends the gap work and forgets the second room.
    static func seedStore(at root: URL) async throws {
        let store = try await CompactionStore.create(at: root, spacing: CompactionStore.spacing(5))
        try await store.join(history)
        try await store.join(forgotten)
        let events = try await store.history(20, prefix: "c", in: history)
        try await store.history(30, prefix: "f", in: forgotten, batch: 30)
        try await store.read(upTo: events[19], in: history)
        for index in 0..<2 {
            try await store.recordFetch(of: try EventId("$missing\(index)"), in: history, outcome: .notFound, atCommit: 1)
        }
        try await store.endGapWork()
        try await store.forget(forgotten)
        await store.release()
    }
}

/// What the next owner found and made of the store.
struct CompactionRecovery: Sendable {
    /// The store as the dead owner left it.
    let left: Fingerprint
    /// The store after the next owner's run.
    let resumed: Fingerprint
}

/// What the store holds.
struct Fingerprint: Sendable, Equatable, CustomStringConvertible {
    /// The history room's main sequence: its event IDs, and `gap` for each gap.
    let main: [String]
    /// Messages, state events and items left of the forgotten room.
    let forgotten: [Int64]
    /// Whole-store counts: events, references, search rows, kept search facts, relations, boundaries, fetch records.
    let counts: [Int64]
    /// Rows left without their event.
    let orphans: Int64

    /// The fingerprint of `store`, read in one snapshot (the matrix's first case pays for one per reference chunk).
    static func of(_ store: CompactionStore) async throws -> Fingerprint {
        let history = CompactionSeed.history.rawValue
        let forgotten = CompactionSeed.forgotten.rawValue
        return try await store.read { snapshot throws(StoreFailure) in
            var counts: [Int64] = []
            for probe in [CountProbe.events, .eventReferences, .searchRows, .keptRows, .relations, .boundaries, .fetchRecords] {
                counts.append(try snapshot.query(probe, NoBindings()).first ?? 0)
            }
            var left: [Int64] = []
            for probe in [RoomCountProbe.messages, .stateEvents, .items] {
                left.append(try snapshot.query(probe, forgotten).first ?? 0)
            }
            let orphanSearch = try snapshot.query(CountProbe.orphanSearchRows, NoBindings()).first ?? 0
            let orphanDerived = try snapshot.query(CountProbe.orphanDerivedRows, NoBindings()).first ?? 0
            return Fingerprint(
                main: try snapshot.query(MainItemsProbe.ofRoom, history).map { $0.event ?? "gap" }, forgotten: left, counts: counts,
                orphans: orphanSearch + orphanDerived)
        }
    }

    /// A short form for failure messages.
    var description: String {
        "main \(main.count) (\(main.prefix(2))) forgotten \(forgotten) counts \(counts) orphans \(orphans)"
    }
}

extension CrashRunEnd {
    /// The boundary a killed incarnation died at (`name#k`), or `survived`.
    var text: String {
        switch self {
        case .survived: "survived"
        case .killed(let boundary): boundary.text
        }
    }
}
