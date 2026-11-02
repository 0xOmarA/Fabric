import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// What a process does with an account whose directory the logout journal's wipe retired (EI 1.11, backbone 3.1): only
/// the store's creation makes `accounts/<AccountKey>/`, so neither a command submitted after the wipe nor an ownership
/// attempt that meets the retirement brings it back, and each ends in the state the retirement implies. Each test runs
/// in the app and in the agent.
@Suite(.scratchDirectory)
struct RetiredDirectoryRuntimeTests {
    /// A submitter asked for after the wipe removed the directory and its tombstone, as for a notification response
    /// already in flight (`ProcessAccounts` dropped the inbox writer when the account began logging out), is
    /// unavailable and creates nothing; a journal still at `wipingLocal` that asks for the wipe lease afterwards finds
    /// the directory gone instead of a recreated one whose store is missing, on which it would wait forever.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aSubmitterAskedForAfterTheWipeIsUnavailableAndTheDirectoryStaysGone(role: RuntimeRole) async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: role, time: time.timeSource)
        let account = try await unit.signIn()
        let process = try unit.processRuntime()
        let tombstone = LocalWipe(paths: unit.paths).tombstone(of: account.key)
        try FileManager.default.moveItem(at: StoreLocation(root: unit.paths, account: account.key).paths.directory, to: tombstone)
        try FileManager.default.removeItem(at: tombstone)

        // Act
        let lookup = await process.accounts.submitter(for: account.key)
        let presentAfterTheSubmitter = unit.storeExists(account.key)
        let refusal: WipeLeaseFailure?
        do throws(WipeLeaseFailure) {
            try await process.coordinator.acquireForWipe(account.key).release()
            refusal = nil
        } catch {
            refusal = error
        }

        // Assert
        guard case .unavailable = lookup else {
            Issue.record("a submitter was opened for a wiped account")
            return
        }
        #expect(!presentAfterTheSubmitter)
        #expect(refusal == .alreadyWiped)
        #expect(!unit.storeExists(account.key))
    }

    /// The ownership loop's acquisition meets the retirement: it waits for the lock another process holds, that process
    /// retires the directory under it and lets go, and the acquisition fails `accountDirectoryMissing`. The loop retries
    /// rather than blocking on the acquisition, so its next attempt's custody check finds the store missing and the
    /// account blocks on custody, the retirement's own reason; the directory stays gone.
    @Test(arguments: [RuntimeRole.app, .agent])
    func anAcquisitionThatMeetsTheRetirementRetriesAndBlocksOnCustody(role: RuntimeRole) async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: role, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let holder = try await unit.holdLockElsewhere(account.key)
        let process = try unit.processRuntime()
        let states = OwnershipRecorder(process.coordinator, account: account.key)
        let running = time.activity.root("test.process") { await process.run() }
        await states.waitFor { $0 == .acquiring }

        // Act
        try FileManager.default.moveItem(
            at: StoreLocation(root: unit.paths, account: account.key).paths.directory, to: LocalWipe(paths: unit.paths).tombstone(of: account.key))
        holder.release()
        let history = await states.waitFor { state in
            if case .observing(.blocked) = state {
                return true
            }
            return state.isOwning
        }
        await time.settle()
        let present = unit.storeExists(account.key)
        await process.quit(.terminating)
        await running.value

        // Assert
        let firstBlock = history.first { state in
            if case .observing(.blocked) = state {
                return true
            }
            return state.isOwning
        }
        #expect(firstBlock == .observing(.blocked(.custody)))
        #expect(!present)
    }
}
