import FabricAPI
import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Each account's lock kept in the registry from the process's restriction reports (CR-W12-72; DESIGN 3.20.6
/// "Relaunch"), and the restriction watch of a process that starts from a stored lock: `StoredLocks` stores a lock with
/// the server's reason and removes it when the lock is proven lifted or the server suspends the account instead, never
/// storing a suspension; a watch that starts locked reads locked until the first request the server answers.
@Suite(.scratchDirectory)
struct StoredLocksTests {
    /// The server's reason of the lock.
    static let reason = UserText("Locked by an administrator")

    /// A lock signal stores the lock with its reason, a suspension of the same account removes it and stores nothing,
    /// a lock again stores it, and a lift removes it.
    @Test func locksAreStoredWithTheirReasonAndRemovedBySuspensionOrLift() async throws {
        // Arrange
        let rig = try await LockRig.make()
        let locks = StoredLocks(registry: rig.registry)

        // Act
        await locks.record(.restricted(rig.account, .locked, reason: Self.reason))
        let locked = try await rig.registry.lock(of: rig.account)
        await locks.record(.restricted(rig.account, .suspended, reason: UserText("Suspended")))
        let suspended = try await rig.registry.lock(of: rig.account)
        await locks.record(.restricted(rig.account, .locked, reason: nil))
        let lockedAgain = try await rig.registry.lock(of: rig.account)
        await locks.record(.lifted(rig.account))
        let lifted = try await rig.registry.lock(of: rig.account)

        // Assert
        #expect(locked == .locked(AccountLock(reason: Self.reason)))
        #expect(suspended == .unlocked)
        #expect(lockedAgain == .locked(AccountLock(reason: nil)))
        #expect(lifted == .unlocked)
    }

    /// A watch that starts from a stored lock reads locked, and another refusal with the same reason signals nothing
    /// new; the first request begun afterwards that the server answers proves the lock lifted and signals it to the
    /// process's reports, which is what clears the stored lock.
    @Test func watchStartingFromAStoredLockLiftsAtTheFirstAnsweredRequest() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let reports = RestrictionReports()
        let signals = reports.signals()
        let watch = AccountRestrictionWatch(account: account, reports: reports, stored: .locked(AccountLock(reason: Self.reason)))
        let atLaunch = watch.current
        watch.refused(.locked, reason: Self.reason, kind: AccountRequestKind(of: GetTokenOwner()))
        let order = watch.begin()

        // Act
        watch.answered(AccountRequestKind(of: GetTokenOwner()), began: order)
        let first = await signals.first { _ in true }

        // Assert
        #expect(atLaunch == .restricted(.locked))
        #expect(watch.current == .unrestricted)
        #expect(first == .lifted(account))
    }
}

/// A registry in a scratch folder with one active account.
private struct LockRig {
    /// The registry.
    let registry: AccountRegistry
    /// The account.
    let account: AccountKey

    /// A registry with an active account.
    static func make() async throws -> LockRig {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "stored-locks"))
        let registry = try await AccountRegistry.open(paths, writer: .agent, profile: .host, signals: RecordedSignals())
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let row = try await app.create(
            NewRegistration(
                key: account, userId: try UserId("@me:fabric.test"), deviceId: try DeviceId("LOCKDEVICE"),
                homeserver: try HomeserverURL(validating: "https://fabric.test")))
        guard case .applied(let creating) = try await app.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await app.transition(account, from: creating.sequence, to: .active)
        else {
            Issue.record("the account could not be made active")
            return LockRig(registry: registry, account: account)
        }
        return LockRig(registry: registry, account: account)
    }
}
