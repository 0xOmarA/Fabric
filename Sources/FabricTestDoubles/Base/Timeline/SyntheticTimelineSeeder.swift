package import FabricCore
package import FabricStore
package import Foundation
internal import FabricTestTime

/// Writes a `SyntheticTimeline` into an account store and reads it back (PLAN W0.6, ES 1.10).
///
/// Seeding runs through the real `FencedWriter`, a few hundred rooms per transaction, so a seeded store has
/// the fence, the commit counter and the change feed of a real one, and 2,000 rooms take a second rather
/// than 2,000 commits. `seedFreshRoot` builds the whole thing for a benchmark that needs a store under a
/// folder and nothing else; `digest(of:)` reads the rows back so a test can prove that what is stored is
/// exactly what the timeline planned.
///
/// ```swift
/// let seeded = try await SyntheticTimelineSeeder(timeline).seedFreshRoot(at: folder, account: account)
/// ```
package struct SyntheticTimelineSeeder: Sendable {
    /// The content to write.
    package let timeline: SyntheticTimeline
    /// How many rooms each transaction writes.
    package let roomsPerTransaction: RoomBatchSize

    /// The instant every seeding commit carries (backbone 3.7, docs/TESTING.md 2): seeded rows hold their own
    /// timestamps and a seeding commit has no attention to classify, so the commit's time decides nothing and a manual
    /// clock that never moves stamps them all, never the real clock.
    private static let commitInstant = ManualClock().continuousInstant

    /// A seeder of `timeline` writing `roomsPerTransaction` rooms per commit.
    package init(_ timeline: SyntheticTimeline, roomsPerTransaction: RoomBatchSize = .standard) {
        self.timeline = timeline
        self.roomsPerTransaction = roomsPerTransaction
    }

    /// Writes every room through `writer`, whose store must have `SyntheticTimelineModule` registered.
    package func seed(into writer: FencedWriter) async throws(SyntheticSeedingError) -> SeedingReport {
        var report = SeedingReport(rooms: 0, events: 0, commits: 0)
        for start in stride(from: 0, to: timeline.spec.roomCount, by: roomsPerTransaction.rooms) {
            let end = min(start + roomsPerTransaction.rooms, timeline.spec.roomCount)
            let batch = try (start..<end).map { (index: Int) throws(SyntheticSeedingError) -> SyntheticRoom in
                try Self.converting(SyntheticSeedingError.timeline) { () throws(SyntheticTimelineError) in
                    try timeline.room(at: index)
                }
            }
            let committed = try await write(batch, through: writer)
            report = report.adding(rooms: batch.count, events: committed, commits: 1)
        }
        return report
    }

    /// Creates an account store under `folder` with the synthetic module, seeds it and releases the writer, so
    /// the next process can open the store like any other.
    package func seedFreshRoot(at folder: URL, account: AccountKey) async throws(SyntheticSeedingError)
        -> SeededRoot
    {
        let secrets = EphemeralSecretStore()
        let paths = FabricPaths(root: folder)
        let location = StoreLocation(root: paths, account: account)
        try Self.converting(SyntheticSeedingError.secrets) { () throws(EphemeralSecretStoreError) in
            try secrets.provisionSealingKey(.sealingKey, seed: timeline.spec.seed)
        }
        let modules = try Self.converting(SyntheticSeedingError.modules) { () throws(SchemaModuleSetError) in
            try SchemaModuleSet.accountStore([SyntheticTimelineModule.self])
        }
        _ = try Self.converting(SyntheticSeedingError.store) { () throws(StoreFailure) in
            try AccountStoreFile.create(location, modules: modules, creator: .app)
        }
        let writer = try Self.makeWriter(
            at: location, lease: try await Self.acquireLease(of: location, modules: modules),
            sealing: secrets.sealingKeyProvider(for: .sealingKey))
        let report = try await seed(into: writer)
        await writer.release()
        return SeededRoot(paths: paths, store: location, report: report)
    }

    /// The digest of the rows a store holds, to compare with `SyntheticTimeline.digest()`.
    package static func digest(of readers: ReaderPool) async throws(StoreFailure) -> SyntheticTimelineDigest {
        try await readers.read { snapshot throws(StoreFailure) in
            var digester = SyntheticTimelineDigester()
            for room in try snapshot.query(SyntheticRoomRows.all, NoBindings()) {
                digester.addRoom(
                    index: room.index, roomId: room.roomId, name: room.name,
                    lastActivityMilliseconds: room.lastActivityMilliseconds)
            }
            for event in try snapshot.query(SyntheticEventRows.all, NoBindings()) {
                digester.addEvent(
                    roomIndex: event.roomIndex, position: event.position, eventId: event.eventId,
                    sender: event.sender, originServerTimestamp: event.originServerTimestamp, body: event.body)
            }
            return digester.finish()
        }.value
    }

    /// One transaction: the batch's rooms and their messages. Returns the number of messages written.
    private func write(_ batch: [SyntheticRoom], through writer: FencedWriter) async throws(SyntheticSeedingError)
        -> Int
    {
        let context = CommitContext(attention: .none, now: Self.commitInstant, receivedAt: Self.commitInstant)
        return try await Self.convertingAsync(SyntheticSeedingError.store) { () async throws(StoreFailure) in
            try await writer.write(.job(JobName("syntheticTimelineSeed"), TraceID.random()), context: context) {
                transaction throws(StoreFailure) in
                var events = 0
                for room in batch {
                    let scope = DirtyScope.room(room.roomId)
                    try transaction.execute(
                        SyntheticRoomInsert.room,
                        Parameters(room.index, room.roomId.rawValue, room.name, room.lastActivityMilliseconds),
                        effect: .changes([.summary: [scope]]))
                    for event in room.events {
                        try transaction.execute(
                            SyntheticEventInsert.event,
                            Parameters(
                                room.index, event.position, event.eventId.rawValue, event.sender.rawValue,
                                event.originServerTimestamp, event.body),
                            effect: .changes([.timeline: [scope]]))
                        events += 1
                    }
                }
                return events
            }.value
        }
    }

    /// Acquires the store as the app role without waiting.
    private static func acquireLease(of location: StoreLocation, modules: SchemaModuleSet)
        async throws(SyntheticSeedingError) -> OwnershipLease
    {
        do {
            return try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber)
                .acquire(location, as: .app, wait: .immediate)
        } catch {
            throw .ownership(error)
        }
    }

    /// The writer that consumes `lease`, with no projections registered.
    private static func makeWriter(
        at location: StoreLocation, lease: consuming OwnershipLease, sealing: some SealingKeyProvider
    ) throws(SyntheticSeedingError) -> FencedWriter {
        do {
            return try FencedWriter(
                store: location, lease: lease, registry: .empty, sealing: sealing, feed: ChangeFeed())
        } catch {
            throw .store(error)
        }
    }

    /// Runs `body` and wraps its failure as a seeding failure, so each step keeps its own typed error until
    /// the one place that names where it came from.
    private static func converting<Value, Failure: Error>(
        _ wrap: (Failure) -> SyntheticSeedingError, _ body: () throws(Failure) -> Value
    ) throws(SyntheticSeedingError) -> Value {
        do {
            return try body()
        } catch {
            throw wrap(error)
        }
    }

    /// `converting` for a step that awaits.
    private static func convertingAsync<Value, Failure: Error>(
        _ wrap: (Failure) -> SyntheticSeedingError, _ body: () async throws(Failure) -> Value
    ) async throws(SyntheticSeedingError) -> Value {
        do {
            return try await body()
        } catch {
            throw wrap(error)
        }
    }
}

/// How many rooms one seeding transaction writes: at least one.
package struct RoomBatchSize: Sendable, Hashable {
    /// The number of rooms.
    package let rooms: Int

    /// Validates a positive count.
    package init(_ rooms: Int) throws(SyntheticSeedingError) {
        guard rooms >= 1 else {
            throw .batchSizeNotPositive(rooms)
        }
        self.rooms = rooms
    }

    /// A few hundred rooms per commit: large enough that 2,000 rooms commit in a handful of transactions,
    /// small enough that no single transaction approaches the writer's 200 ms budget by a wide margin.
    package static let standard = RoomBatchSize(validated: 250)

    /// Wraps a count known to be valid.
    private init(validated rooms: Int) {
        self.rooms = rooms
    }
}

/// What a seeding run wrote.
package struct SeedingReport: Sendable, Equatable {
    /// Rooms written.
    package let rooms: Int
    /// Messages written.
    package let events: Int
    /// Transactions committed.
    package let commits: Int

    /// A report from its parts.
    package init(rooms: Int, events: Int, commits: Int) {
        self.rooms = rooms
        self.events = events
        self.commits = commits
    }

    /// This report plus one more batch.
    fileprivate func adding(rooms: Int, events: Int, commits: Int) -> SeedingReport {
        SeedingReport(rooms: self.rooms + rooms, events: self.events + events, commits: self.commits + commits)
    }
}

/// A store `seedFreshRoot` created.
package struct SeededRoot: Sendable {
    /// The data root holding the store.
    package let paths: FabricPaths
    /// The seeded account store.
    package let store: StoreLocation
    /// What was written.
    package let report: SeedingReport

    /// A seeded root from its parts.
    package init(paths: FabricPaths, store: StoreLocation, report: SeedingReport) {
        self.paths = paths
        self.store = store
        self.report = report
    }
}

/// Why seeding failed.
package enum SyntheticSeedingError: Error, Sendable, Equatable {
    /// The timeline could not produce a room.
    case timeline(SyntheticTimelineError)
    /// The store refused a write or could not be created.
    case store(StoreFailure)
    /// The store could not be acquired for writing.
    case ownership(OwnershipFailure)
    /// The module list was refused.
    case modules(SchemaModuleSetError)
    /// The sealing key could not be provisioned.
    case secrets(EphemeralSecretStoreError)
    /// A transaction writes at least one room.
    case batchSizeNotPositive(Int)
}
