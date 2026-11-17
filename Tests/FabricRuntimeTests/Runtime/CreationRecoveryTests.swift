import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Account creation and its recovery through the app's production parts (EI 1.9; PLAN W12.5 build notes a and b):
/// `AccountCreation` with the app's store step (`AppStoreCreation`) over a process environment, and the environment's
/// `CreationRecovery`, the one `ProcessRuntime.run()` runs at the app's launch. The creation killed in process at each
/// of its points and resolved by the next launch is FabricIntegrationTests'
/// `AccountLifecycleCrashMatrixTests.halfCreatedAccountIsFinishedOrUndoneByTheNextLaunchAtEveryCreationPoint`. Injected failures are armed for the test's own tasks only
/// (`CrashPoints.withRules` over the unit's data root), so creations of tests running beside it never meet them, and
/// every Keychain deadline runs on a manual clock nothing moves.
@Suite(.scratchDirectory)
struct CreationRecoveryTests {
    /// A creation held in its custody check, right after its binding transaction (the Keychain's read waits for the
    /// user), is skipped by a recovery run of the same process, which leaves its row, item and bound store untouched;
    /// once the Keychain answers, the creation completes `active` with its store and its credentials.
    @Test
    func aRecoveryRunLeavesACreationThatIsStillRunning() async throws {
        // Arrange
        let rig = try await CreationRig.make()
        rig.unit.keychain.holdReads()
        let creating = try rig.startCreation()
        await rig.unit.keychain.waitForHeldRead()
        let held = try #require(try await rig.creatingRows().first)

        // Act
        let resolutions = await rig.unit.environment.creationRecovery.recoverInterrupted()
        let storeDuringHold = FilePresence.of(rig.store(of: held.key).paths.store)
        rig.unit.keychain.openReads()
        let created = try await creating.value.get()

        // Assert
        #expect(resolutions == [CreationResolution(account: held.key, outcome: .left(.running))])
        #expect(storeDuringHold == .present)
        #expect(created == held.key)
        #expect(try await rig.stage(of: created) == .active)
        #expect(try await rig.credentials(of: created) == .written)
    }

    /// The launch's own recovery, run by `ProcessRuntime.run()`, shares the live-creation set with a sign-in that started
    /// before the runtime (a sign-in through a held launch, EI 1.9): the creation is held in its custody check right after
    /// its binding, the runtime starts and its recovery leaves the row (`left(.running)`), which stays `creating` with its
    /// bound store; once the Keychain answers, the creation completes `active` and the runtime owns the account. A
    /// launch recovery with a set of its own would undo the bound store under the running creation.
    @Test
    func theLaunchsRecoveryLeavesASignInThatStartedBeforeTheRuntime() async throws {
        // Arrange
        let time = ManualTimeSource()
        let launch = LaunchRecoveries()
        let rig = CreationRig(time: time, unit: try await RuntimeUnit.make(time: time.timeSource, creationRecoveries: launch))
        rig.unit.keychain.holdReads()
        let creating = try rig.startCreation()
        await rig.unit.keychain.waitForHeldRead()
        let held = try #require(try await rig.creatingRows().first)
        let runtime = try rig.unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: held.key)

        // Act
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await time.settle()
        let resolutions = launch.heard
        let stageDuringHold = try await rig.stage(of: held.key)
        let storeDuringHold = FilePresence.of(rig.store(of: held.key).paths.store)
        rig.unit.keychain.openReads()
        let created = try await creating.value.get()
        _ = await recorder.waitFor(\.isOwning)
        let stage = try await rig.stage(of: created)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(resolutions == [CreationResolution(account: held.key, outcome: .left(.running))])
        #expect(stageDuringHold == .creating(.creatingStore))
        #expect(storeDuringHold == .present)
        #expect(created == held.key)
        #expect(stage == .active)
    }

    /// A creation that fails after its creation transaction committed (before the registry's `active`) is finished at
    /// once: `create` returns the account, whose row is `active` and whose store holds the credentials.
    @Test
    func aCreationThatFailsAfterItsCommitPointIsFinished() async throws {
        // Arrange
        let rig = try await CreationRig.make()
        let rule = CrashScopeRule(name: "creation.afterCreationTransaction", match: .every, action: .fail)

        // Act
        let created = try await CrashPoints.withRules([rule], world: rig.unit.paths.root) { _ in
            try await rig.creation().create(for: .member(try CreationRig.session()))
        }

        // Assert
        #expect(try await rig.stage(of: created) == .active)
        #expect(try await rig.credentials(of: created) == .written)
        #expect(rig.unit.keychain.value(of: rig.unit.namespace.sealingKeyItem(created)) != nil)
    }

    /// A creation that fails without a kill after its binding (a `fail` armed for this test's tasks only) is undone at
    /// once, and only it: its directory, item and row are gone, while a row an earlier process left `creating` with a
    /// bound store keeps its store, item and row until the launch's recovery undoes it. The undo's Keychain delete
    /// runs to its answer: its 2 s deadline is on a manual clock nothing moves.
    @Test
    func failedCreationUnderAScopedFailIsUndoneAloneAndTheEarlierRowWaits() async throws {
        // Arrange
        let rig = try await CreationRig.make()
        let earlier = try await rig.interruptedCreation(.boundWithoutCredentials)
        let rule = CrashScopeRule(name: "creation.afterBinding", match: .every, action: .fail)

        // Act
        let failure = try await CrashPoints.withRules([rule], world: rig.unit.paths.root) { _ in try await rig.failedCreation() }
        let afterFailure = try await rig.registryKeys()
        let earlierStoreAfterFailure = FilePresence.of(rig.store(of: earlier).paths.store)
        let earlierItemAfterFailure = rig.unit.keychain.value(of: rig.unit.namespace.sealingKeyItem(earlier))
        let directoriesAfterFailure = rig.accountDirectories()
        let launch = await rig.unit.environment.creationRecovery.recoverInterrupted()

        // Assert
        #expect(failure == .store(.store(.constraint(ConstraintName(kind: .storeInvariant, detail: "injected at creation.afterBinding")))))
        #expect(afterFailure == [earlier])
        #expect(earlierStoreAfterFailure == .present)
        #expect(earlierItemAfterFailure != nil)
        #expect(directoriesAfterFailure == [earlier.rawValue])
        #expect(launch == [CreationResolution(account: earlier, outcome: .undone)])
        #expect(try await rig.registryKeys().isEmpty)
        #expect(rig.accountDirectories().isEmpty)
        #expect(rig.unit.keychain.value(of: rig.unit.namespace.sealingKeyItem(earlier)) == nil)
    }

    /// The launch's recovery decides each interrupted row from its store alone: a row without a store file, a store
    /// without its binding and a bound store without credentials are undone; a store holding the credentials is
    /// finished `active` with its item kept.
    @Test
    func theLaunchFinishesTheCommittedRowAndUndoesTheOthers() async throws {
        // Arrange
        let rig = try await CreationRig.make()
        let noStore = try await rig.interruptedCreation(.noStore)
        let unbound = try await rig.interruptedCreation(.unbound)
        let bound = try await rig.interruptedCreation(.boundWithoutCredentials)
        let committed = try await rig.interruptedCreation(.committed)

        // Act
        let resolutions = await rig.unit.environment.creationRecovery.recoverInterrupted()

        // Assert
        #expect(Set(resolutions.map(\.account)) == [noStore, unbound, bound, committed])
        #expect(resolutions.first { $0.account == committed }?.outcome == .finished)
        #expect(resolutions.filter { $0.account != committed }.allSatisfy { $0.outcome == .undone })
        #expect(try await rig.registryKeys() == [committed])
        #expect(try await rig.stage(of: committed) == .active)
        #expect(rig.accountDirectories() == [committed.rawValue])
        #expect(rig.unit.keychain.value(of: rig.unit.namespace.sealingKeyItem(committed)) != nil)
        #expect(rig.unit.keychain.value(of: rig.unit.namespace.sealingKeyItem(bound)) == nil)
    }

    /// The registry cannot be read when the app's runtime starts: the creation an earlier process left `creating` is
    /// resolved 2 s later, when the recovery is tried again, not at the next launch. Before, the unreadable registry
    /// resolved nothing until a relaunch, and the interrupted account's row and Keychain item stayed meanwhile.
    @Test
    func aRecoveryTheRegistryRefusedAtLaunchIsTriedAgainAtTwoSeconds() async throws {
        // Arrange
        let rig = try await CreationRig.make()
        let account = try await rig.interruptedCreation(.boundWithoutCredentials)
        let runtime = try rig.unit.processRuntime()
        let failure = RegistryFailure.store(.constraint(ConstraintName(kind: .storeInvariant, detail: "the registry could not be read")))
        await rig.unit.registry.failReads([failure])

        // Act
        let running = rig.unit.environment.time.activity.root("test.runtime") { await runtime.run() }
        await rig.time.settle()
        let keysAtLaunch = try await rig.registryKeys()
        await rig.time.advance(by: .seconds(2))
        await rig.time.settle()
        let keysAfter = try await rig.registryKeys()
        running.cancel()
        await running.value

        // Assert
        #expect(keysAtLaunch == [account])
        #expect(!keysAfter.contains(account))
    }

    /// Only `ENOENT` means "no store file" (PLAN W12.5 build note b): with the search permission of the account directory
    /// removed, looking for the store answers `EACCES`, and the recovery leaves the row, the item and the store as they
    /// are; with the permission back, the next run undoes the bound store without credentials.
    @Test
    func aStoreThatCannotBeLookedForIsLeftForTheNextRun() async throws {
        // Arrange
        let rig = try await CreationRig.make()
        let account = try await rig.interruptedCreation(.boundWithoutCredentials)
        let directory = rig.store(of: account).paths.directory
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: directory.path(percentEncoded: false))

        // Act
        let blocked = await rig.unit.environment.creationRecovery.recoverInterrupted()
        let keysWhileBlocked = try await rig.registryKeys()
        let itemWhileBlocked = rig.unit.keychain.value(of: rig.unit.namespace.sealingKeyItem(account))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        let storeAfterBlock = FilePresence.of(rig.store(of: account).paths.store)
        let readable = await rig.unit.environment.creationRecovery.recoverInterrupted()

        // Assert
        #expect(blocked.count == 1)
        guard case .left(.storeUnreadable) = blocked.first?.outcome else {
            Issue.record("the recovery acted on a store it could not look for: \(blocked)")
            return
        }
        #expect(keysWhileBlocked == [account])
        #expect(itemWhileBlocked != nil)
        #expect(storeAfterBlock == .present)
        #expect(readable == [CreationResolution(account: account, outcome: .undone)])
    }
}

/// What the launch's creation recovery reported, as the runtime's observer hears it.
private final class LaunchRecoveries: CreationRecoveryObserver {
    /// The resolutions, once heard.
    private let resolutions = Mutex<[CreationResolution]?>(nil)

    /// Records the launch's resolutions.
    func recovered(_ resolutions: [CreationResolution]) async {
        self.resolutions.withLock { $0 = resolutions }
    }

    /// The launch's resolutions; `nil` before its recovery ran.
    var heard: [CreationResolution]? {
        resolutions.withLock { $0 }
    }
}

/// One app process's environment with the production creation over it, and rows left as an earlier process's killed
/// creation leaves them.
private struct CreationRig {
    /// The clocks and tracked activity of the process.
    let time: ManualTimeSource
    /// The process.
    let unit: RuntimeUnit

    /// A rig over a fresh unit on a manual source.
    static func make() async throws -> CreationRig {
        let time = ManualTimeSource()
        return CreationRig(time: time, unit: try await RuntimeUnit.make(time: time.timeSource))
    }

    /// Starts a member creation of `session()` as a tracked task; its value is the created account or the failure.
    func startCreation() throws -> Task<Result<AccountKey, AccountCreationFailure>, Never> {
        let creation = creation()
        let session = try Self.session()
        return time.activity.root("test.creation") { () async -> Result<AccountKey, AccountCreationFailure> in
            do throws(AccountCreationFailure) {
                return .success(try await creation.create(for: .member(session)))
            } catch {
                return .failure(error)
            }
        }
    }

    /// The production creation of the unit's process: the app's store step and the environment's recovery.
    func creation() -> AccountCreation {
        AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
    }

    /// A session as a password sign-in issues it.
    static func session() throws -> SignedInSession {
        SignedInSession(
            homeserver: try HomeserverURL(validating: "https://silent.invalid"), userId: try UserId("@creator:fabric.test"),
            deviceId: try DeviceId("CREATORDEV"), api: .legacy,
            tokens: IssuedTokens(access: AccessToken("creation-token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)), signIn: .password)
    }

    /// How a creation that must fail failed, `nil` when it created the account.
    func failedCreation() async throws -> AccountCreationFailure? {
        let session = try Self.session()
        do throws(AccountCreationFailure) {
            _ = try await creation().create(for: .member(session))
            return nil
        } catch {
            return error
        }
    }

    /// The store of `account`.
    func store(of account: AccountKey) -> StoreLocation {
        StoreLocation(root: unit.paths, account: account)
    }

    /// The keys of every registry row.
    func registryKeys() async throws -> [AccountKey] {
        try await unit.registry.accounts().map(\.key)
    }

    /// The rows at `creating`.
    func creatingRows() async throws -> [RegisteredAccount] {
        try await unit.registry.accounts().filter { row in
            if case .creating = row.stage { true } else { false }
        }
    }

    /// `account`'s stage.
    func stage(of account: AccountKey) async throws -> AccountStage? {
        guard case .found(let row) = try await unit.registry.account(account) else {
            return nil
        }
        return row.stage
    }

    /// Whether `account`'s store holds its credentials row, read without the key.
    func credentials(of account: AccountKey) async throws -> CredentialsPresence {
        let pool = try ReaderPool(store: store(of: account), connections: .forRole(.agent), profile: .host, sealing: unit.custodian.sealingKey(for: account))
        return try await pool.read { snapshot throws(StoreFailure) in try CredentialsRecord.exists(in: snapshot) }.value
    }

    /// The account directories under `accounts/`.
    func accountDirectories() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: unit.paths.accounts.path(percentEncoded: false))) ?? []).sorted()
    }

    /// A row at `creating(creatingStore)` with its item, and its store as a kill at `point` leaves it.
    func interruptedCreation(_ point: InterruptedAt) async throws -> AccountKey {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let session = try Self.session()
        let row = try await unit.registry.create(
            NewRegistration(key: account, userId: session.userId, deviceId: session.deviceId, homeserver: session.homeserver))
        let storeID = try StoreID(bytes: (0..<16).map { _ in UInt8.random(in: .min ... .max) })
        let keyBytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        unit.keychain.place(unit.namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + keyBytes + Array(repeating: 0, count: 8))
        guard case .applied = try await unit.registry.transition(account, from: row.sequence, to: .creating(.creatingStore)) else {
            throw RuntimeUnitError.registry
        }
        switch point {
        case .noStore:
            return account
        case .unbound, .boundWithoutCredentials, .committed:
            let modules = try AccountComposition.accountModules()
            try AccountStoreFile.create(store(of: account), identity: storeID, modules: modules, creator: .app)
        }
        guard point != .unbound else {
            return account
        }
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store(of: account), as: .app, wait: .immediate)
        let writer = try FencedWriter(
            store: store(of: account), lease: lease, registry: .empty, sealing: unit.custodian.sealingKey(for: account), feed: ChangeFeed())
        let host = FixedHost()
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: keyBytes)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: session.userId, deviceId: session.deviceId, hostUUID: try host.hostUUID(),
            keyCheck: try KeyCheck(bytes: check), bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        if point == .committed {
            let custody = StoreCustody(custodian: unit.custodian, host: host, bindings: StoreBindingReader(profile: .host), root: unit.paths)
            guard case .usable = await custody.check(account, deadline: .background) else {
                await writer.release()
                throw RuntimeUnitError.custody
            }
            _ = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) { txn throws(StoreFailure) in
                try CredentialsRecord.create(session.credentials, in: &txn)
            }
        }
        await writer.release()
        return account
    }
}

/// Where an earlier process's creation was killed.
private enum InterruptedAt: Equatable {
    /// Before its store file was in place.
    case noStore
    /// After the store file, before the binding.
    case unbound
    /// After the binding, before the creation transaction.
    case boundWithoutCredentials
    /// After the creation transaction, before `active`.
    case committed
}
