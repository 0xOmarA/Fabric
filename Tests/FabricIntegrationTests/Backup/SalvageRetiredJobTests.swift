import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// `e2ee.salvageRetired` at the job level (EI 1.11; run-17 CR-LIFECYCLE, GMISC): a retired store holding planted
/// inbound sessions is salvaged into a new store through drains of the production job at a chosen chunk size, behind
/// `ChunkCountingSalvageJob`, which records how many sessions each committed transaction carried. Every expectation is
/// an exact count; no server, owner or clock is involved, and the retired store's bytes are compared before and after.
@Suite(.scratchDirectory)
struct SalvageRetiredJobTests {
    /// Five sessions salvaged two at a time commit 2, 2 and 1; four commit 2, 2 and an empty last chunk that records the
    /// source done. Either way the new store holds exactly the retired store's sessions, each imported from the retired
    /// store with no backup generation, the source is `done` with every session merged, and the retired store's files are
    /// byte for byte as they were.
    @Test(arguments: zip([5, 4], [[2, 2, 1], [2, 2, 0]]))
    func salvageMergesEverySessionOnceInChunksOfTheChosenSize(sessions count: Int, chunks expected: [Int]) async throws {
        // Arrange
        let rig = try await SalvageJobRig.make(sessions: count, pins: .copied)
        let before = try rig.sourceFiles()

        // Act
        let chunks = try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        let end = try await rig.reading()

        // Assert
        #expect(chunks == expected)
        #expect(end.progress == .finished(.done, merged: Int64(count)))
        #expect(end.sessions == rig.planted)
        #expect(end.importedFromRetiredStore == count)
        #expect(end.backedUp == 0)
        #expect(try rig.sourceFiles() == before)
    }

    /// The salvage of five sessions two at a time fails before its `k`-th commit (`salvage.beforeCommit(k)` = fail, as a
    /// kill there loses the transaction), and a new lease's job drains again: it starts from the stored cursor, so it
    /// commits exactly the sessions after the failed chunk's start (all five for the first, three for the second, one
    /// for the third), and the source ends `done` with the five sessions, each once. A job that planned from the first
    /// session again would commit five every time.
    @Test(arguments: [1, 2, 3])
    func salvageFailedBeforeACommitResumesWithExactlyTheSessionsAfterItsCursor(failing commit: Int) async throws {
        // Arrange
        let rig = try await SalvageJobRig.make(sessions: 5, pins: .copied)
        let rule = CrashScopeRule(name: "salvage.beforeCommit", match: .index(commit), action: .fail)
        let failed = try await CrashPoints.withRules([rule], world: try TestScratch.newFolder(named: "world")) { _ async throws -> [Int] in
            try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        }

        // Act
        let resumed = try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        let end = try await rig.reading()

        // Assert
        #expect(failed == Array(repeating: 2, count: commit - 1))
        #expect(resumed == [[2, 2, 1], [2, 1], [1]][commit - 1])
        #expect(end.progress == .finished(.done, merged: 5))
        #expect(end.sessions == rig.planted)
        #expect(end.importedFromRetiredStore == 5)
    }

    /// The source's previous owner still holds `owner.lock` (a yielding owner finishing a `/sync` response, build note
    /// d): the salvage merges the three sessions the source holds but leaves it `running`, and a drain with nothing new
    /// commits nothing and keeps it so. The old owner then commits a fourth session and lets go: the next drain merges
    /// it and records the source `done` with four. A salvage that ended the source while its owner could still commit
    /// would lose the fourth session.
    @Test func sourceIsDoneOnlyAfterItsPreviousOwnerCommittedItsLastSessionAndLetGo() async throws {
        // Arrange
        let rig = try await SalvageJobRig.make(sessions: 3, pins: .copied)
        rig.sources.ownerHoldsTheLock(true)
        let held = try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        let heldProgress = try await rig.reading().progress
        let idle = try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        let idleProgress = try await rig.reading().progress
        let last = try await rig.plantInSource(1)
        rig.sources.ownerHoldsTheLock(false)

        // Act
        let released = try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        let end = try await rig.reading()

        // Assert
        #expect(held == [2, 1])
        #expect(heldProgress.isRunning(merged: 3))
        #expect(idle == [])
        #expect(idleProgress.isRunning(merged: 3))
        #expect(released == [1])
        #expect(end.progress == .finished(.done, merged: 4))
        #expect(end.sessions == (rig.planted + last).sorted())
    }

    /// Pins of a source this Mac created are copied with its last chunk; a source retired `copiedFromAnotherMac` gives
    /// its sessions only (EI 1.11, owner decision 13's delegation). The retired store holds Bob's master key verified: the
    /// new store, which pins nothing for Bob, has it verified after a `copied` salvage and has no pin after a
    /// `notCopied` one; a new store that already holds another key for Bob keeps it. The session is merged every time.
    @Test(arguments: [PinCase.copiedIntoNoPin, .notCopiedIntoNoPin, .copiedOverAnotherKey])
    func verifiedPinsAreCopiedOnlyFromStoresThisMacCreatedAndNeverOverAnotherKey(_ pinCase: PinCase) async throws {
        // Arrange
        let rig = try await SalvageJobRig.make(sessions: 1, pins: pinCase.pins)
        try await rig.pinVerified(SalvageJobRig.bob, master: SalvageJobRig.bobKey, inSource: true)
        if pinCase == .copiedOverAnotherKey {
            try await rig.pinVerified(SalvageJobRig.bob, master: SalvageJobRig.otherKey, inSource: false)
        }

        // Act
        _ = try await rig.drain(chunk: SalvageChunkSize(sessions: 2))
        let pin = try await rig.targetPin(of: SalvageJobRig.bob)
        let end = try await rig.reading()

        // Assert
        #expect(pin == pinCase.expectedPin)
        #expect(end.progress == .finished(.done, merged: 1))
        #expect(end.sessions == rig.planted)
    }
}

/// One case of the pin copy: the source's pins and what the new store already pins.
enum PinCase: String, Sendable, CustomTestStringConvertible {
    /// A source this Mac created, a new store pinning nothing for Bob.
    case copiedIntoNoPin
    /// A source retired `copiedFromAnotherMac`, a new store pinning nothing for Bob.
    case notCopiedIntoNoPin
    /// A source this Mac created, a new store holding another key for Bob, verified.
    case copiedOverAnotherKey

    /// The source's pins.
    var pins: SalvagedPins {
        switch self {
        case .copiedIntoNoPin, .copiedOverAnotherKey: .copied
        case .notCopiedIntoNoPin: .notCopied
        }
    }

    /// Bob's pin in the new store after the salvage, as `key state`; `nil` for none.
    var expectedPin: String? {
        switch self {
        case .copiedIntoNoPin: "\(SalvageJobRig.bobKey.map(String.init).joined(separator: ",")) verified"
        case .notCopiedIntoNoPin: nil
        case .copiedOverAnotherKey: "\(SalvageJobRig.otherKey.map(String.init).joined(separator: ",")) verified"
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

extension SalvageProgress {
    /// Whether the salvage is `running` with `merged` sessions merged, whatever its cursor.
    func isRunning(merged count: Int64) -> Bool {
        if case .running(_, let merged) = self {
            return merged == count
        }
        return false
    }
}

/// A retired store with planted sessions and the new store its salvage merges into.
struct SalvageJobRig: Sendable {
    /// The user both devices belong to.
    static let user = "@alice:fabric.test"
    /// Bob, whose master key the retired store verified.
    static let bob = "@bob:fabric.test"
    /// Bob's master key as the retired store verified it.
    static let bobKey: [UInt8] = Array(repeating: 7, count: 32)
    /// Another key of Bob's.
    static let otherKey: [UInt8] = Array(repeating: 9, count: 32)
    /// The room of every planted session.
    static let room = "!salvage:fabric.test"

    /// The retired store.
    let source: E2EEStore
    /// Its device.
    let sourceDevice: OwnDevice
    /// Its device's keys, the creator of every planted session.
    let keys: DeviceKeyPair
    /// The new store.
    let target: E2EEStore
    /// The new device.
    let own: OwnDevice
    /// The retired store as the job reads it.
    let sources: ScriptedSalvageSources
    /// The sessions planted before the salvage, sorted.
    let planted: [String]

    /// A retired store with `count` sessions whose pins are `pins`, and an empty new store.
    static func make(sessions count: Int, pins: SalvagedPins) async throws -> SalvageJobRig {
        let user = try UserId(Self.user)
        let sourceDevice = OwnDevice(user: user, device: try DeviceId("RETIREDDEV"), account: try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        let source = try await E2EEStore.create(account: sourceDevice.account)
        let keys = try await ImportFixture.prepare(source, own: sourceDevice)
        let own = OwnDevice(user: user, device: try DeviceId("NEWDEVICE"), account: try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"))
        let target = try await E2EEStore.create(account: own.account)
        let planted = try await SessionSeeds.plant(
            count, in: try RoomId(Self.room), store: source, own: sourceDevice, keys: keys, decryption: Self.decryption(for: sourceDevice))
        let sources = ScriptedSalvageSources(source: SalvageSource(account: sourceDevice.account, pins: pins), readers: source.readers)
        return SalvageJobRig(
            source: source, sourceDevice: sourceDevice, keys: keys, target: target, own: own, sources: sources, planted: planted.sorted())
    }

    /// The decryption service of `device`'s store.
    private static func decryption(for device: OwnDevice) -> DecryptionService {
        DecryptionService(device: device, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
    }

    /// Plants `count` more sessions in the retired store, as its previous owner committing a late response would;
    /// returns their IDs.
    func plantInSource(_ count: Int) async throws -> [String] {
        try await SessionSeeds.plant(count, in: try RoomId(Self.room), store: source, own: sourceDevice, keys: keys, decryption: Self.decryption(for: sourceDevice))
    }

    /// Writes `master` verified for `user` into the retired store (`inSource`) or the new one.
    func pinVerified(_ user: String, master: [UInt8], inSource: Bool) async throws {
        let id = try UserId(user)
        _ = try await (inSource ? source : target).write { txn throws(StoreFailure) in
            try IdentityPins.adoptVerified(id, master: master, in: &txn)
        }
    }

    /// `user`'s pin in the new store as `key state`, `nil` when it pins nothing.
    func targetPin(of user: String) async throws -> String? {
        let id = try UserId(user)
        return try await target.read { snapshot throws(StoreFailure) -> String? in
            guard case .interned(let nid) = try snapshot.lookup(id), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return "\(pin.masterKey.map(String.init).joined(separator: ",")) \(pin.state)"
        }
    }

    /// Runs one drain of a new job (a new lease) salvaging in chunks of `chunk`, its key queries (of the users whose pins
    /// it copies) queued, never sent; returns the sessions of each committed transaction, in order.
    func drain(chunk: SalvageChunkSize) async throws -> [Int] {
        let record = SalvageChunkRecord()
        var kinds = IntentKindRegistry()
        try kinds.register(QueryKeysKind(device: own, sender: KeyImportRefusingSender()))
        let job = SalvageRetiredJob(own: own, sources: sources, decryption: Self.decryption(for: own), creator: IntentCreator(kinds: kinds), chunk: chunk)
        var jobs = DeferredJobRegistry()
        try jobs.register(ChunkCountingSalvageJob(job: job, record: record))
        _ = try await JobDrain(
            writer: target.writer, readers: target.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource, jitter: .none
        ).drainAvailable()
        return record.committed
    }

    /// The new store's salvage of the retired store and its sessions.
    func reading() async throws -> SalvageJobReading {
        let account = sourceDevice.account
        return try await target.read { snapshot throws(StoreFailure) in
            let rows = try snapshot.query(SalvagedSessionsQuery.all, NoBindings())
            return SalvageJobReading(
                progress: try RetiredSalvageRecords.progress(of: account, in: snapshot), sessions: rows.map(\.sessionId).sorted(),
                importedFromRetiredStore: rows.filter { $0.provenance.contains("retiredStore") }.count, backedUp: rows.filter(\.backedUp).count)
        }
    }

    /// The retired store's files and bytes.
    func sourceFiles() throws -> [String: Data] {
        try StoreFiles.read(source.location.paths.directory)
    }
}

/// What the new store holds after a salvage.
struct SalvageJobReading: Sendable {
    /// The salvage's progress.
    let progress: SalvageProgress
    /// Its inbound session IDs, sorted.
    let sessions: [String]
    /// How many of them came from the retired store.
    let importedFromRetiredStore: Int
    /// How many have a backup generation.
    let backedUp: Int
}

/// One inbound session of the new store: its ID, provenance and whether a backup generation took it.
private struct SalvagedSessionRow: SQLRowDecodable, Sendable {
    /// `session_id`.
    let sessionId: String
    /// `provenance_ref`, as text.
    let provenance: String
    /// Whether `backed_up_gen` is set.
    let backedUp: Bool

    /// Decodes `session_id, provenance_ref, backed_up_gen IS NOT NULL`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sessionId = try row.text(0)
        provenance = String(decoding: try row.blob(1), as: UTF8.self)
        backedUp = try row.int64(2) == 1
    }
}

/// Every inbound session of a store.
private enum SalvagedSessionsQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One session.
    typealias Row = SalvagedSessionRow

    /// The SQL.
    var sql: StaticString { "SELECT session_id, provenance_ref, backed_up_gen IS NOT NULL FROM inbound_megolm ORDER BY session_id" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// The retired store as a test scripts it: always readable through its readers, its previous owner holding
/// `owner.lock` while the test says so.
final class ScriptedSalvageSources: RetiredSalvageSources {
    /// The one source.
    let sources: [SalvageSource]
    /// Its readers.
    private let readers: ReaderPool
    /// Whether its previous owner holds the lock.
    private let held = Mutex(false)

    /// `source`, read through `readers`.
    init(source: SalvageSource, readers: ReaderPool) {
        sources = [source]
        self.readers = readers
    }

    /// Sets whether the previous owner holds the lock.
    func ownerHoldsTheLock(_ holds: Bool) {
        held.withLock { $0 = holds }
    }

    /// The readers.
    func open(_ source: SalvageSource) async -> SalvageSourceOpening {
        .readers(readers)
    }

    /// Whether the test says the lock is held.
    func previousOwnerMayCommit(_ source: SalvageSource) async -> Bool {
        held.withLock { $0 }
    }
}

/// `SalvageRetiredJob` as the drain runs it, recording the sessions of each transaction that committed: the count is
/// staged in the job's own commit and kept only once the transaction committed.
struct ChunkCountingSalvageJob: DeferredJob {
    /// The real job's name.
    static let name = SalvageRetiredJob.name
    /// The real job's policy.
    static let drainPolicy = SalvageRetiredJob.drainPolicy
    /// The real job's priority.
    static let priority = SalvageRetiredJob.priority

    /// The job under test.
    let job: SalvageRetiredJob
    /// The committed chunks.
    let record: SalvageChunkRecord

    /// Forwards.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<SalvagePlan> {
        try job.prepareChunk(snapshot)
    }

    /// Forwards.
    func compute(_ plan: SalvagePlan) async throws(JobFailure) -> SalvageChunk {
        try await job.compute(plan)
    }

    /// Commits through the real job and stages the sessions its outcome reports.
    func commit(_ output: SalvageChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let outcome = try job.commit(output, in: &txn)
        if case .progressed(let processed) = outcome {
            record.stage(processed)
        }
        return outcome
    }

    /// Keeps the staged count, then forwards.
    func committed(_ output: SalvageChunk) {
        record.confirm()
        job.committed(output)
    }
}

/// The sessions of each committed salvage transaction.
final class SalvageChunkRecord: Sendable {
    /// Staged and committed counts.
    private let counts = Mutex(StagedCounts())

    /// Stages the count of the transaction in hand.
    func stage(_ count: Int) {
        counts.withLock { $0.staged = count }
    }

    /// Keeps the staged count: its transaction committed.
    func confirm() {
        counts.withLock { counts in
            if let staged = counts.staged {
                counts.committed.append(staged)
            }
            counts.staged = nil
        }
    }

    /// The committed counts, in order.
    var committed: [Int] {
        counts.withLock { $0.committed }
    }
}

/// The mutable part of a `SalvageChunkRecord`.
private struct StagedCounts: Sendable {
    /// The count of the transaction in hand.
    var staged: Int?
    /// The committed counts.
    var committed: [Int] = []
}
