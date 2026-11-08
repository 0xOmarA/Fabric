import FabricAccount
import FabricCore
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The account runtime's search damage sink (DC 14.8, CR-W6-3): damage a window's query met is written by the account's
/// owner as the rebuild request of the table family the query read, and nothing is written while this process does
/// not own the account. The runs use the agent role, whose drain never runs the app-only `searchVerification` job, so
/// the request stays in the store for the assertion.
@Suite(.scratchDirectory)
struct AccountSearchDamageTests {
    /// Directory damage reported while the process owns the account is committed as the directories rebuild alone, and
    /// message index damage reported after it adds the message index rebuild.
    @Test func damageReportedToTheOwnerRequestsTheRebuildOfTheFamilyItHit() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        let sink = AccountSearchDamage(account: account.key, coordinator: runtime.coordinator)

        // Act
        let directories = await sink.record(.directories)
        let afterDirectories = try await Self.requestedRebuilds(in: owner)
        let messages = await sink.record(.messageIndex)
        let afterMessages = try await Self.requestedRebuilds(in: owner)
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(directories == .requested)
        #expect(afterDirectories == [.directories])
        #expect(messages == .requested)
        #expect(afterMessages == [.directories, .messageIndex])
    }

    /// Damage reported while no runtime of this process owns the account writes nothing and says so.
    @Test func damageReportedWhereNoRuntimeOwnsTheAccountWritesNothing() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let sink = AccountSearchDamage(account: account.key, coordinator: runtime.coordinator)

        // Act
        let recording = await sink.record(.directories)

        // Assert
        #expect(recording == .notOwnedHere)
    }

    /// The rebuilds `owner`'s store has waiting.
    private static func requestedRebuilds(in owner: AccountRuntime) async throws -> Set<SearchRebuildTarget> {
        try await owner.readers.read { snapshot throws(StoreFailure) in
            try SearchVerificationJob.requestedRebuilds(in: snapshot)
        }.value
    }
}
