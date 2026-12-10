import Dispatch
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `StoreReadWork` (agent access 17.3's `accessWork`, CR-W12-109): one store file's tally of the statements its readers
/// ran, the SQLite steps they took and the rows they returned, summed across every reader connection opened on that
/// file and kept apart from every other store's; every kind of snapshot statement adds to it, one at a time.
@Suite(.scratchDirectory)
struct StoreReadWorkTests {
    /// Two reader pools on one store, each with its own connection, add their snapshots' queries to the store's one
    /// tally: two statements, the steps each snapshot counted, and the rows they returned (three labels, and the one
    /// total recomputed from them). A second store read by no one in between reads nothing.
    @Test func storeTallySumsEveryReaderConnectionOfThatStoreOnly() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let other = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        for label in ["one", "two", "three"] {
            try await writer.insertProbe(label: label)
        }
        let first = try fixture.readers(connections: 1)
        let second = try fixture.readers(connections: 1)
        let otherReaders = try other.readers(connections: 1)
        _ = try await otherReaders.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }
        let before = StoreReadWork.of(fixture.store.paths.store).reading
        let otherBefore = StoreReadWork.of(other.store.paths.store).reading

        // Act
        let labelSteps = try await first.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.query(ProbeLabels.all, NoBindings())
            return snapshot.statementSteps
        }.value
        let totalSteps = try await second.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.query(ProbeTotals.computed, "!probe:example.org")
            return snapshot.statementSteps
        }.value
        let read = StoreReadWork.of(fixture.store.paths.store).reading - before
        let otherRead = StoreReadWork.of(other.store.paths.store).reading - otherBefore

        // Assert
        #expect(labelSteps > 0)
        #expect(totalSteps > 0)
        #expect(read == StoreReadReading(statements: 2, statementSteps: labelSteps + totalSteps, rows: 4))
        #expect(otherRead == .zero)
    }

    @Test func aNewSnapshotUsesTheFreeReaderWhileAnotherReadIsBusy() async throws {
        let fixture = try StoreFixture.fresh()
        let readers = try fixture.readers(connections: 2)
        let entered = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }

        async let held = readers.read { _ in
            entered.continuation.yield(())
            return release.wait(timeout: .now() + .seconds(5)) == .success
        }
        var signal = entered.stream.makeAsyncIterator()
        _ = await signal.next()

        // Two consecutive reads use the free connection even after a full rotation.
        _ = try await readers.read { _ in 1 }
        _ = try await readers.read { _ in 2 }
        release.signal()
        let unblocked = try await held.value
        #expect(unblocked)
    }

    /// Interning lookups count like queries: a snapshot that looks up one interned user and one the store never
    /// interned adds two statements, every step the snapshot took and the one row found.
    @Test func interningLookupsCountTheirStatementsStepsAndRows() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh(modules: [DataCoreModule.self, ProbeModule.self])
        let writer = try await fixture.writer()
        let known = try UserId("@known:example.org")
        let unknown = try UserId("@unknown:example.org")
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.intern(known)
        }
        let readers = try fixture.readers(connections: 1)
        let before = StoreReadWork.of(fixture.store.paths.store).reading

        // Act
        let steps = try await readers.read { snapshot throws(StoreFailure) -> Int64 in
            _ = try snapshot.lookup(known)
            _ = try snapshot.lookup(unknown)
            return snapshot.statementSteps
        }.value
        let read = StoreReadWork.of(fixture.store.paths.store).reading - before

        // Assert
        #expect(steps > 0)
        #expect(read == StoreReadReading(statements: 2, statementSteps: steps, rows: 1))
    }

    /// Each counted read a snapshot offers, run alone on a store that interned one room, user and event and runs one
    /// data migration: it adds exactly one statement, the steps the snapshot took and the rows it found (one when the
    /// identifier is interned or the job runs, none otherwise).
    @Test(arguments: CountedRead.allCases)
    func eachCountedReadAddsOneStatementItsStepsAndItsRows(read: CountedRead) async throws {
        // Arrange
        let fixture = try StoreFixture.fresh(modules: [DataCoreModule.self, ProbeModule.self])
        let writer = try await fixture.writer()
        let seeded = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) -> SeededStore in
            let room = try txn.intern(SeededStore.room)
            let user = try txn.intern(SeededStore.user)
            let event = try txn.intern(SeededStore.event, receivedIn: room).nid
            try txn.startMigrationJob(SeededStore.runningJob, total: 10)
            return SeededStore(room: room, user: user, event: event)
        }.value
        let readers = try fixture.readers(connections: 1)
        let before = StoreReadWork.of(fixture.store.paths.store).reading

        // Act
        let steps = try await readers.read { snapshot throws(StoreFailure) -> Int64 in
            try read.run(in: snapshot, seeded: seeded)
            return snapshot.statementSteps
        }.value
        let tallied = StoreReadWork.of(fixture.store.paths.store).reading - before

        // Assert
        #expect(steps > 0)
        #expect(tallied == StoreReadReading(statements: 1, statementSteps: steps, rows: read.rows))
    }
}

/// One counted read of a snapshot, of an identifier the store interned or one it never did, of a running job or a
/// complete one.
enum CountedRead: CaseIterable, Sendable, CustomTestStringConvertible {
    /// `lookup(_ room:)` of the interned room.
    case internedRoom
    /// `lookup(_ room:)` of a room never interned.
    case unknownRoom
    /// `lookup(_ user:)` of the interned user.
    case internedUser
    /// `lookup(_ user:)` of a user never interned.
    case unknownUser
    /// `lookup(_ event:)` of the interned event.
    case internedEvent
    /// `lookup(_ event:)` of an event never interned.
    case unknownEvent
    /// `identifier(of:)` of the room's integer.
    case roomIdentifier
    /// `identifier(of:)` of a room integer never handed out.
    case unknownRoomIdentifier
    /// `identifier(of:)` of the user's integer.
    case userIdentifier
    /// `identifier(of:)` of a user integer never handed out.
    case unknownUserIdentifier
    /// `identifier(of:)` of the event's integer.
    case eventIdentifier
    /// `identifier(of:)` of an event integer never handed out.
    case unknownEventIdentifier
    /// `migrationJob(_:)` of the running job.
    case runningJob
    /// `migrationJob(_:)` of a job with no row (complete).
    case completeJob
    /// `runningMigrationJobs()`, which lists the one running job.
    case runningJobs

    /// The rows the read finds.
    var rows: Int64 {
        switch self {
        case .internedRoom, .internedUser, .internedEvent, .roomIdentifier, .userIdentifier, .eventIdentifier, .runningJob, .runningJobs: 1
        case .unknownRoom, .unknownUser, .unknownEvent, .unknownRoomIdentifier, .unknownUserIdentifier, .unknownEventIdentifier, .completeJob: 0
        }
    }

    /// Runs the read, alone, in `snapshot` of the store `seeded` describes.
    func run(in snapshot: borrowing ReadTransaction, seeded: SeededStore) throws(StoreFailure) {
        switch self {
        case .internedRoom: _ = try snapshot.lookup(SeededStore.room)
        case .unknownRoom: _ = try snapshot.lookup(SeededStore.otherRoom)
        case .internedUser: _ = try snapshot.lookup(SeededStore.user)
        case .unknownUser: _ = try snapshot.lookup(SeededStore.otherUser)
        case .internedEvent: _ = try snapshot.lookup(SeededStore.event)
        case .unknownEvent: _ = try snapshot.lookup(SeededStore.otherEvent)
        case .roomIdentifier: _ = try snapshot.identifier(of: seeded.room)
        case .unknownRoomIdentifier: _ = try snapshot.identifier(of: SeededStore.unusedRoom)
        case .userIdentifier: _ = try snapshot.identifier(of: seeded.user)
        case .unknownUserIdentifier: _ = try snapshot.identifier(of: SeededStore.unusedUser)
        case .eventIdentifier: _ = try snapshot.identifier(of: seeded.event)
        case .unknownEventIdentifier: _ = try snapshot.identifier(of: SeededStore.unusedEvent)
        case .runningJob: _ = try snapshot.migrationJob(SeededStore.runningJob)
        case .completeJob: _ = try snapshot.migrationJob(SeededStore.completeJob)
        case .runningJobs: _ = try snapshot.runningMigrationJobs()
        }
    }

    /// The name shown in the test report.
    var testDescription: String {
        String(describing: self)
    }
}

/// What the seeding commit interned and started, and the identifiers it left alone.
struct SeededStore: Sendable {
    /// The interned room's integer.
    let room: RoomNid
    /// The interned user's integer.
    let user: UserNid
    /// The interned event's integer.
    let event: EventNid

    /// The interned room.
    static let room = try! RoomId("!counted:example.org")
    /// A room never interned.
    static let otherRoom = try! RoomId("!other:example.org")
    /// The interned user.
    static let user = try! UserId("@counted:example.org")
    /// A user never interned.
    static let otherUser = try! UserId("@other:example.org")
    /// The interned event.
    static let event = try! EventId("$counted")
    /// An event never interned.
    static let otherEvent = try! EventId("$other")
    /// A room integer never handed out.
    static let unusedRoom = try! RoomNid(9_999)
    /// A user integer never handed out.
    static let unusedUser = try! UserNid(9_999)
    /// An event integer never handed out.
    static let unusedEvent = try! EventNid(9_999)
    /// The job the seeding commit started.
    static let runningJob = DataMigrationJobID("probe.counted")
    /// A job with no row.
    static let completeJob = DataMigrationJobID("probe.finished")
}
