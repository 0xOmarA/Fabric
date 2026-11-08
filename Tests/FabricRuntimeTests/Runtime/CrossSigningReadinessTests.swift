import CryptoKit
import FabricAccount
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// EI 1.12's `crossSigningReady` item and EI 1.28's silent bootstrap, as production's `CrossSigningDriver` and
/// `CrossSigningReadinessLoop` decide them over a real store: the bootstrap runs only for an account with no master key
/// whose device keys are published, never over a published identity, never a second time after one succeeded, and a
/// bootstrap that ended otherwise is not restarted by every later trust commit. Nothing here reads or waits on the time: the backup waits and the commit
/// contexts use manual clocks.
@Suite(.scratchDirectory)
struct CrossSigningReadinessTests {
    /// Another device published a valid master key that has not verified this device and nothing was recorded for the
    /// item: the loop writes nothing for it (it keeps watching for the held verifications, PLAN W12.5), so no bootstrap
    /// ever replaces the existing identity.
    @Test func existingIdentityStartsNoBootstrapInTheLoop() async throws {
        // Arrange
        let unit = try await ReadinessUnit.make()
        try await unit.ownKeysQueried(master: .valid)

        // Act
        let progress = try await unit.runLoop()

        // Assert
        #expect(progress == .watching)
        #expect(try await unit.liveBootstraps() == 0)
        #expect(try await unit.recordedWork() == BootstrapWork.none)
    }

    /// The own query lists a master key that is invalid (it does not carry the `master` usage): the trust graph reads no
    /// identity for trust, but a key is published, so the acquisition's evaluation waits for the user and starts no
    /// bootstrap over it. Before, the driver read "no identity" and started one.
    @Test func invalidPublishedMasterIsNeverBootstrappedOver() async throws {
        // Arrange
        let unit = try await ReadinessUnit.make()
        try await unit.ownKeysQueried(master: .wrongUsage)

        // Act
        let standing = try await unit.evaluateChecklist()
        let progress = try await unit.runLoop()

        // Assert
        #expect(standing == .awaitingUser)
        #expect(progress == .watching)
        #expect(try await unit.liveBootstraps() == 0)
    }

    /// The own query lists no master key, but this device's keys are not published yet: neither the acquisition's
    /// evaluation nor the loop starts the bootstrap, whose device signature the server would refuse, and the loop keeps
    /// watching for the commit that records the publication.
    @Test func unpublishedDeviceKeysStartNoBootstrap() async throws {
        // Arrange
        let unit = try await ReadinessUnit.make(deviceKeys: .uploading)
        try await unit.ownKeysQueried(master: .none)

        // Act
        let standing = try await unit.evaluateChecklist()
        let progress = try await unit.runLoop()

        // Assert
        #expect(standing == .awaitingUser)
        #expect(progress == .watching)
        #expect(try await unit.liveBootstraps() == 0)
        #expect(try await unit.recordedWork() == BootstrapWork.none)
    }

    /// The own query lists no master key, so the loop starts the silent bootstrap and keeps watching.
    @Test func noMasterKeyStartsTheBootstrap() async throws {
        // Arrange
        let unit = try await ReadinessUnit.make()
        try await unit.ownKeysQueried(master: .none)

        // Act
        let progress = try await unit.runLoop()

        // Assert
        #expect(progress == .watching)
        #expect(try await unit.liveBootstraps() == 1)
    }

    /// This store's bootstrap succeeded and its intent is gone, but the own keys still read no master key (a query
    /// older than the publication): neither the loop nor the next acquisition's evaluation starts a second bootstrap,
    /// which would try to replace the identity just published; the item keeps naming the bootstrap that succeeded.
    @Test func succeededBootstrapIsNeverStartedAgain() async throws {
        // Arrange
        let unit = try await ReadinessUnit.make()
        try await unit.ownKeysQueried(master: .none)
        let published = try await unit.recordEndedBootstrap(.succeeded)

        // Act
        let progress = try await unit.runLoop()
        let standing = try await unit.evaluateChecklist()

        // Assert
        #expect(progress == .watching)
        #expect(standing == .inProgress(published))
        #expect(try await unit.liveBootstraps() == 0)
        #expect(try await unit.recordedWork() == .running(published))
    }

    /// The recorded bootstrap ended without publishing (another identity superseded it) and the own keys still read no
    /// master key: the loop starts no new bootstrap at this or any later trust commit of the lease; the next
    /// acquisition's evaluation is the retry EI 1.12 allows.
    @Test func endedBootstrapIsNotRestartedByTheLoop() async throws {
        // Arrange
        let unit = try await ReadinessUnit.make()
        try await unit.ownKeysQueried(master: .none)
        _ = try await unit.recordEndedBootstrap(.resetSuperseded)

        // Act
        let progress = try await unit.runLoop()
        let bootstrapsAfterLoop = try await unit.liveBootstraps()
        let standing = try await unit.evaluateChecklist()

        // Assert
        #expect(progress == .watching)
        #expect(bootstrapsAfterLoop == 0)
        guard case .inProgress = standing else {
            Issue.record("the acquisition's evaluation should retry the bootstrap, got \(standing)")
            return
        }
        #expect(try await unit.liveBootstraps() == 1)
    }
}

/// One account store with the identity-operation kind registered, for the `crossSigningReady` tests.
private struct ReadinessUnit {
    /// The store and its writer.
    let bound: BoundStore
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// This device.
    let own: OwnDevice

    /// A fresh store for `@alice:fabric.test` on `ALICEDEVICE` whose device keys got as far as `deviceKeys`; nothing it
    /// registers reaches a server.
    static func make(deviceKeys: Publication = .published) async throws -> ReadinessUnit {
        let fixture = try await CryptoStore.fresh()
        let feed = ChangeFeed()
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: .empty, sealing: fixture.keys, feed: feed)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: fixture.store.account)
        let account = try DeviceIdentity.generate(for: own)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            try RawBinding.insert(in: &txn)
            try OlmAccountStore.create(account, in: &txn)
            try OlmAccountStore.setDeviceKeysState(deviceKeys, in: &txn)
        }
        let sender = UnreachableServer()
        var kinds = IntentKindRegistry()
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let readers = try fixture.readers()
        let context = IdentityOperationContext(
            device: own, sender: sender,
            editing: SharedDocumentSecretEditor(editor: SharedDocumentEditor(account: own.user, accountKey: own.account, sender: sender), device: own.device),
            backupJobs: BackupJobs(), progress: BackupRowWaiter(readers: readers, feed: feed, time: ManualTimeSource().timeSource), creator: IntentCreator(kinds: kinds))
        try kinds.register(IdentityOperationsKind(context: context))
        return ReadinessUnit(bound: BoundStore(fixture: fixture, writer: writer), feed: feed, kinds: kinds, own: own)
    }

    /// Records an own `/keys/query` answer listing `master` (and no device), as the device-list query applies it.
    func ownKeysQueried(master: ListedMaster) async throws {
        let own = own
        let creator = IntentCreator(kinds: kinds)
        let listed = try master.object(for: own.user)
        try await write { txn throws(StoreFailure) in
            _ = try DeviceTracker(creator: creator).track([own.user], in: &txn)
            let issued = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            let result = DeviceKeysQueryResult(
                failedServers: [], devices: [own.user: [:]], masterKeys: listed.map { [own.user: $0] } ?? [:], selfSigningKeys: [:],
                userSigningKeys: [:])
            _ = try DeviceQueryApplication.apply(result, to: issued, validation: .never, in: &txn)
        }
    }

    /// Starts a bootstrap, records it as the item's work, ends its journal with `end` and removes its settled intent,
    /// as the intent engine's pruning of a settled intent leaves it; returns its ID.
    func recordEndedBootstrap(_ end: IdentityOperationEnd) async throws -> IntentID {
        let operations = IdentityOperations(kinds: kinds)
        let prepared = try PreparedIdentityOperation.bootstrapCrossSigning()
        return try await write { txn throws(StoreFailure) in
            let id = try operations.start(prepared, in: &txn)
            _ = try DeviceBootstrap.evaluate(with: BootstrapDrivers([RecordingDriver(work: id)]), in: &txn)
            try IdentityJournal.end(id, end, in: &txn)
            try txn.execute(PrunedIntent.delete, id.bytes, effect: .bookkeeping)
            return id
        }
    }

    /// Evaluates the checklist with production's cross-signing driver, as an acquisition does; returns the item's standing.
    func evaluateChecklist() async throws -> BootstrapStanding {
        let driver = CrossSigningDriver(own: own, operations: IdentityOperations(kinds: kinds), material: .generate())
        let checklist = try await write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: BootstrapDrivers([driver]), in: &txn) }
        return checklist[.crossSigningReady]
    }

    /// Runs production's readiness loop until it ends or reports its first pass as watching, then stops it.
    func runLoop() async throws -> LoopProgress {
        let loop = CrossSigningReadinessLoop(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, own: own, kinds: kinds,
            context: { Self.commitContext })
        let liveness = LivenessReporter(loop: CrossSigningReadinessLoop.name)
        let running = Task { try await loop.run(liveness: liveness) }
        let progress = await withTaskGroup(of: LoopProgress.self) { group -> LoopProgress in
            group.addTask {
                _ = await running.result
                return .ended
            }
            group.addTask {
                await liveness.waitForProgress(beyond: 0)
                return .watching
            }
            let first = await group.next() ?? .ended
            running.cancel()
            group.cancelAll()
            return first
        }
        if case .failure(let failure) = await running.result {
            throw failure
        }
        return progress
    }

    /// The commit context of the loop's writes: an instant of a manual clock, since nothing here reads the time.
    static var commitContext: CommitContext {
        let now = ManualClock().continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The bootstrap intents that are live (pending or awaiting observation).
    func liveBootstraps() async throws -> Int64 {
        try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try txn.query(LiveIntentCount.ofKind, IdentityOperationsKind.id.rawValue).first ?? 0
        }
    }

    /// The work the `crossSigningReady` row records.
    func recordedWork() async throws -> BootstrapWork {
        try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try DeviceBootstrap.rows(in: txn).first { $0.item == .crossSigningReady }?.work ?? BootstrapWork.none
        }
    }

    /// Runs `body` in one fenced write.
    private func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }
}

/// How far a loop run got.
private enum LoopProgress: Sendable, Equatable {
    /// `run` returned: nothing more for this lease.
    case ended
    /// Its first pass ended watching for the next commit.
    case watching
}

/// The master key an own query lists.
private enum ListedMaster {
    /// None.
    case none
    /// A valid master key of the user.
    case valid
    /// A key of the user without the `master` usage, stored as invalid.
    case wrongUsage

    /// The listed object for `user`.
    func object(for user: UserId) throws -> Decoded<CrossSigningKeyObject>? {
        let usage: String
        switch self {
        case .none: return nil
        case .valid: usage = "master"
        case .wrongUsage: usage = "self_signing"
        }
        let key = try Ed25519PublicKey(validating: Array(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)).base64
        let text = #"{"user_id":"\#(user.rawValue)","usage":["\#(usage)"],"keys":{"ed25519:\#(key)":"\#(key)"}}"#
        return Decoded<CrossSigningKeyObject>.decode(from: try JSONDocument.parse(Array(text.utf8)).root)
    }
}

/// A driver that records `work` for `crossSigningReady`, so a test can place a bootstrap in the item's row.
private struct RecordingDriver: BootstrapItemDriver {
    /// The intent to record.
    let work: IntentID

    /// `crossSigningReady`.
    var item: BootstrapItem { .crossSigningReady }

    /// Never met.
    func condition(in txn: borrowing WriteTransaction) throws(StoreFailure) -> BootstrapCondition {
        .unmet
    }

    /// The given intent.
    func start(in txn: inout WriteTransaction) throws(StoreFailure) -> BootstrapStart {
        .intent(work)
    }
}

/// Removes a settled intent's row, as the engine's pruning does.
private enum PrunedIntent: StoreStatement {
    /// By intent ID.
    case delete

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent WHERE intent_id = ?" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Counts the live intents of one kind.
private enum LiveIntentCount: StoreQuery {
    /// Pending or awaiting observation.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
