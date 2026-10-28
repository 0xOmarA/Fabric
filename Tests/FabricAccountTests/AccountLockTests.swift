import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The account locks `registry.sqlite` stores (`account_lock`, CR-W12-72; DESIGN 3.20.6 "Relaunch"): either writer
/// stores the lock of a listed account with the server's reason, every later open reads it back, clearing it removes it,
/// and removing the account's row removes its lock in the same transaction.
@Suite(.scratchDirectory)
struct AccountLockTests {
    /// A lock the agent stores for a listed account is read back with its reason by a registry opened afterwards (the
    /// next launch's), a lock for an account the registry does not list is not stored, and the account's final removal
    /// takes its lock with it.
    @Test func lockTheAgentStoresReadsBackAfterReopenAndGoesWithTheAccount() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "locks"))
        let signals = RecordingSignals()
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let agent = try await AccountRegistry.open(paths, writer: .agent, profile: .host, signals: signals)
        let key = try AccountKey("00112233445566778899aabbccddeeff")
        let absent = try AccountKey("ffeeddccbbaa99887766554433221100")
        try await Self.register(key, in: app)
        let lock = AccountLock(reason: UserText("Locked by an administrator"))

        // Act
        try await agent.storeLock(lock, for: key)
        try await agent.storeLock(lock, for: absent)
        let relaunched = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let stored = try await relaunched.locks()
        let storedOne = try await relaunched.lock(of: key)
        let storedAbsent = try await relaunched.lock(of: absent)
        try await Self.walkToRemoval(key, app: app, agent: agent)
        let afterRemoval = try await relaunched.locks()

        // Assert
        #expect(stored == [key: lock])
        #expect(storedOne == .locked(lock))
        #expect(storedAbsent == .unlocked)
        #expect(afterRemoval == [:])
    }

    /// Clearing a stored lock removes it and posts `accountsChanged` once, so another process's session state reads
    /// again; clearing when none is stored posts nothing, and a lock stored again replaces the reason.
    @Test func clearingALockRemovesItAndPostsOnlyWhenOneWasStored() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "locks"))
        let signals = RecordingSignals()
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let key = try AccountKey("00112233445566778899aabbccddeeff")
        try await Self.register(key, in: app)
        let before = signals.signals.count

        // Act
        try await app.clearLock(of: key)
        let afterEmptyClear = signals.signals.count
        try await app.storeLock(AccountLock(reason: UserText("first")), for: key)
        try await app.storeLock(AccountLock(reason: nil), for: key)
        let replaced = try await app.lock(of: key)
        try await app.clearLock(of: key)
        let cleared = try await app.lock(of: key)

        // Assert
        #expect(afterEmptyClear == before)
        #expect(replaced == .locked(AccountLock(reason: nil)))
        #expect(cleared == .unlocked)
        #expect(signals.signals.count == before + 3)
    }

    /// Registers `key` and makes it active, as login does.
    static func register(_ key: AccountKey, in app: AccountRegistry) async throws {
        let row = try await app.create(
            NewRegistration(
                key: key, userId: try UserId("@bob:example.org"), deviceId: try DeviceId("BOBDEVICE"),
                homeserver: try HomeserverURL(validating: "https://example.org/")))
        guard case .applied(let creating) = try await app.transition(key, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await app.transition(key, from: creating.sequence, to: .active)
        else {
            Issue.record("the account could not be made active")
            return
        }
    }

    /// Walks `key` through the logout journal and removes its row, as the journal does.
    static func walkToRemoval(_ key: AccountKey, app: AccountRegistry, agent: AccountRegistry) async throws {
        var stages: [(AccountRegistry, AccountStage)] = [
            (app, .loggingOut(.stoppingOwners)), (agent, .loggingOut(.savingServerLogout)), (agent, .loggingOut(.wipingLocal)),
            (agent, .loggingOut(.serverLogout)),
        ]
        while !stages.isEmpty {
            let (writer, stage) = stages.removeFirst()
            guard case .found(let row) = try await app.account(key), case .applied = try await writer.transition(key, from: row.sequence, to: stage) else {
                Issue.record("the journal step to \(stage) did not apply")
                return
            }
        }
        guard case .found(let row) = try await app.account(key) else {
            Issue.record("the account's row is gone before its removal")
            return
        }
        _ = try await agent.remove(key, expected: row.sequence)
    }
}
