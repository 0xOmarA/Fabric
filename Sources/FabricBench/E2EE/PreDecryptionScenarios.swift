internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricTestDoubles

/// `e2ee.megolmDecrypt500Events`: DC's prepare stage pre-decrypts 500 encrypted events across 50 rooms, one task
/// per room on a snapshot of the app's four readers, within 15 ms (EI 1.33).
///
/// `prepare` stores ten events per room, each room's encrypted by its own session, and delivers every session.
/// Each run pre-decrypts every room concurrently, as the prepare stage does, against the same store: nothing is
/// recorded, so every run decrypts all 500 events again, and a run that decrypted fewer fails.
package struct MegolmDecrypt500Events: BenchScenario {
    /// `e2ee.megolmDecrypt500Events`.
    package let name: ScenarioName
    /// Reported against a median of 15 ms.
    package let budget: Budget?
    /// Enough runs for a stable median.
    package let plan: MeasurementPlan
    /// Where the store goes.
    private let workspace = BenchWorkspace()
    /// The store, its service and the rooms' events, built by `prepare`.
    private let state = BenchSlot<PreDecryptionFixture>()

    /// Rooms of the batch.
    static let rooms = 50
    /// Events per room.
    static let eventsPerRoom = 10

    /// The scenario with its budget.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("e2ee.megolmDecrypt500Events")
        budget = try Budget.declared(.median, limit: .milliseconds(15))
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 5, measuredRuns: 40)) ?? .standard
    }

    /// Stores the rooms' events and delivers their sessions.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let store = try await PreparedStore.create(in: workspace)
        do throws(StoreFailure) {
            let backup = try BenchInvariant.lifted("backup version") { () throws(JSONDecodingError) in try BackupVersion("1") }
            var rooms: [BenchRoom] = []
            for index in 0..<Self.rooms {
                let room = try BenchInvariant.lifted("room id") { () throws(IdentifierError) in try RoomId("!e2ee\(index):bench.example") }
                let session = try BenchSession.encrypt(count: Self.eventsPerRoom, label: "r\(index)", in: room)
                let refs = try await store.store([session], in: room)
                _ = try await store.deliver([try session.copy(in: room, provenance: .backup(backup))], through: store.ingest().decryption)
                rooms.append(BenchRoom(id: room, refs: refs))
            }
            state.set(PreDecryptionFixture(store: store, decryption: store.ingest().decryption, rooms: rooms))
        } catch {
            throw .preparation(.seeding(.store(error)))
        }
    }

    /// Pre-decrypts every room concurrently and checks that all 500 events decrypted.
    package func iterate() async throws(BenchFailure) {
        guard let fixture = state.get() else {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        let expected = Self.rooms * Self.eventsPerRoom
        let decrypted: Int
        do throws(StoreFailure) {
            decrypted = try await Self.preDecrypt(fixture.rooms, with: fixture.decryption, readers: fixture.store.readers)
        } catch {
            throw .iteration(.seeding(.store(error)))
        }
        guard decrypted == expected else {
            throw .iteration(.unexpectedCount(expected: expected, actual: decrypted))
        }
    }

    /// Releases the writer and removes the store.
    package func teardown() async {
        await state.get()?.store.release()
        workspace.remove()
    }

    /// Pre-decrypts each room in its own task, as DC's prepare stage does; returns how many events decrypted.
    @concurrent private static func preDecrypt(_ rooms: [BenchRoom], with decryption: DecryptionService, readers: ReaderPool) async throws(StoreFailure)
        -> Int
    {
        let results = await withTaskGroup(of: Result<Int, StoreFailure>.self) { group in
            for room in rooms {
                group.addTask {
                    do throws(StoreFailure) {
                        return .success(try await decryption.preDecrypt(room.refs, room: room.id, readers: readers).decrypted)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            return await group.reduce(into: [Result<Int, StoreFailure>]()) { $0.append($1) }
        }
        var decrypted = 0
        for result in results {
            decrypted += try result.get()
        }
        return decrypted
    }
}

/// `e2ee.coldStartZeroDecryptions`: a relaunch over 5,000 already decrypted events performs zero Megolm
/// decryptions before the first frame (EI 1.33, C74).
///
/// `prepare` stores 5,000 events of 50 sessions in one room and decrypts them once, as the first launch does.
/// Each run is a relaunch: a fresh decryption service, with its own meter and ratchet cache, pre-decrypts the
/// re-requested batch (which prepares nothing, every event having a row), re-applies it (every result already
/// stored) and reads every payload as the first frame does. A run that decrypts anything, or shows fewer than
/// 5,000 payloads, fails. EI 1.33 states this row as a count, which gates in the unit suite
/// (`DecryptionCountTests`); the time is reported only.
package struct ColdStartZeroDecryptions: BenchScenario {
    /// `e2ee.coldStartZeroDecryptions`.
    package let name: ScenarioName
    /// No time target: EI 1.33 states this row as a count, which every run checks.
    package let budget: Budget?
    /// Enough runs for a stable median.
    package let plan: MeasurementPlan
    /// Where the store goes.
    private let workspace = BenchWorkspace()
    /// The store and the stored events, built by `prepare`.
    private let state = BenchSlot<ColdStartFixture>()

    /// Sessions of the room.
    static let sessions = 50
    /// Events per session.
    static let eventsPerSession = 100
    /// Events the first launch decrypts per transaction.
    static let chunk = 500

    /// The scenario.
    package init() throws(BenchCatalogError) {
        name = try ScenarioName.declared("e2ee.coldStartZeroDecryptions")
        budget = nil
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 3, measuredRuns: 20)) ?? .standard
    }

    /// Stores the events and decrypts them once.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let store = try await PreparedStore.create(in: workspace)
        let expected = Self.sessions * Self.eventsPerSession
        let decrypted: Int
        do throws(StoreFailure) {
            let backup = try BenchInvariant.lifted("backup version") { () throws(JSONDecodingError) in try BackupVersion("1") }
            let room = try BenchInvariant.lifted("room id") { () throws(IdentifierError) in try RoomId("!coldstart:bench.example") }
            let sessions = try (0..<Self.sessions).map { index throws(StoreFailure) in
                try BenchSession.encrypt(count: Self.eventsPerSession, label: "c\(index)", in: room)
            }
            let firstLaunch = store.ingest()
            _ = try await store.deliver(
                try sessions.map { session throws(StoreFailure) in try session.copy(in: room, provenance: .backup(backup)) },
                through: firstLaunch.decryption)
            let refs = try await store.store(sessions, in: room)
            var total = 0
            for start in stride(from: 0, to: refs.count, by: Self.chunk) {
                let chunk = Array(refs[start..<min(start + Self.chunk, refs.count)])
                total += try await store.decrypt(chunk, in: room, prepared: .none, with: firstLaunch).decrypted
            }
            decrypted = total
            state.set(ColdStartFixture(store: store, room: room, refs: refs))
        } catch {
            throw .preparation(.seeding(.store(error)))
        }
        guard decrypted == expected else {
            throw .preparation(.unexpectedCount(expected: expected, actual: decrypted))
        }
    }

    /// Relaunches over the decrypted events and checks that nothing was decrypted again.
    package func iterate() async throws(BenchFailure) {
        guard let fixture = state.get() else {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        let relaunch = fixture.store.ingest()
        let counts: ColdStartCounts
        do throws(StoreFailure) {
            counts = try await Self.relaunch(relaunch, over: fixture)
        } catch {
            throw .iteration(.seeding(.store(error)))
        }
        let expected = fixture.refs.count
        guard counts.prepared == 0 else {
            throw .iteration(.unexpectedCount(expected: 0, actual: counts.prepared))
        }
        guard counts.alreadyDecrypted == expected else {
            throw .iteration(.unexpectedCount(expected: expected, actual: counts.alreadyDecrypted))
        }
        guard counts.shown == expected else {
            throw .iteration(.unexpectedCount(expected: expected, actual: counts.shown))
        }
        let decryptions = relaunch.decryption.meter.megolmDecryptions
        guard decryptions == 0 else {
            throw .iteration(.unexpectedCount(expected: 0, actual: decryptions))
        }
    }

    /// Releases the writer and removes the store.
    package func teardown() async {
        await state.get()?.store.release()
        workspace.remove()
    }

    /// The launch path over the stored events: pre-decryption, the batch step and the first frame's reads.
    private static func relaunch(_ ingest: CryptoIngest, over fixture: ColdStartFixture) async throws(StoreFailure) -> ColdStartCounts {
        let refs = fixture.refs
        let prepared = try await ingest.decryption.preDecrypt(refs, room: fixture.room, readers: fixture.store.readers)
        let reapplied = try await fixture.store.decrypt(refs, in: fixture.room, prepared: prepared, with: ingest)
        let shown = try await fixture.store.read { snapshot throws(StoreFailure) in
            let reader = DecryptedPayloadReader()
            var shown = 0
            for ref in refs {
                guard case .decrypted(let decrypted) = try reader.read(ref.nid, in: snapshot), (try? decrypted.payload.contents()) != nil
                else {
                    continue
                }
                shown += 1
            }
            return shown
        }
        return ColdStartCounts(prepared: prepared.count, alreadyDecrypted: reapplied.alreadyDecrypted, shown: shown)
    }
}

/// One room's stored encrypted events.
struct BenchRoom: Sendable {
    /// The room.
    let id: RoomId
    /// Its events.
    let refs: [EncryptedEventRef]
}

/// What `MegolmDecrypt500Events` prepares.
private struct PreDecryptionFixture: Sendable {
    /// The store.
    let store: DecryptionBenchStore
    /// The service every run pre-decrypts with, as one running app does.
    let decryption: DecryptionService
    /// The rooms.
    let rooms: [BenchRoom]
}

/// What `ColdStartZeroDecryptions` prepares.
private struct ColdStartFixture: Sendable {
    /// The store.
    let store: DecryptionBenchStore
    /// The room.
    let room: RoomId
    /// The decrypted events.
    let refs: [EncryptedEventRef]
}

/// What one relaunch found.
private struct ColdStartCounts {
    /// Events the prepare stage pre-decrypted.
    let prepared: Int
    /// Events the batch step found already decrypted.
    let alreadyDecrypted: Int
    /// Payloads the first frame read.
    let shown: Int
}

/// Creating a scenario's store, its failures reported as the bench framework's preparation failure.
enum PreparedStore {
    /// A fresh decryption store in a new folder of `workspace`.
    static func create(in workspace: BenchWorkspace) async throws(BenchFailure) -> DecryptionBenchStore {
        let folder = try workspace.freshFolder()
        do {
            return try await DecryptionBenchStore.create(in: folder)
        } catch {
            throw .preparation(.seeding(error))
        }
    }
}
