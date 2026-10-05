import FabricCore
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Ownership: the kernel lock, the fencing generation and the lease (backbone 3.2; BB-A1, C27).
@Suite(.scratchDirectory)
struct OwnershipTests {
    /// BB-A1 with two OS processes on one store: the stale process's transaction rolls back with `fenced`
    /// and no row from it exists. The second process reaches the store through a replaced lock file (F2),
    /// the lock bypass the fence exists for.
    @Test func staleWriterIsFencedAfterGenerationBump() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let stale = try await fixture.writer()
        try await stale.insertProbe(label: "before")
        try FileManager.default.removeItem(at: fixture.store.paths.ownerLock)
        let child = try ChildProcess.start(.bumpGenerationAndWrite, root: fixture.root.root)
        let childResult = try await child.result()

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            try await stale.insertProbe(label: "stale")
        }
        let repeated = await #expect(throws: StoreFailure.self) {
            try await stale.insertProbe(label: "stale again")
        }

        // Assert
        #expect(childResult == "generation=2")
        #expect(failure == .fenced(expected: try OwnershipGeneration(1), found: try OwnershipGeneration(2)))
        #expect(repeated == .fenced(expected: try OwnershipGeneration(1), found: try OwnershipGeneration(2)))
        #expect(try await fixture.labels() == ["before", "child"])
    }

    /// Once fenced, a writer stays revoked even after the newer owner releases: it never takes the stored generation as
    /// its own again, and none of its rows reach the store (backbone 3.2).
    @Test func fencedWriterStaysRevokedWithoutTouchingTheStore() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let stale = try await fixture.writer()
        try FileManager.default.removeItem(at: fixture.store.paths.ownerLock)
        let fresh = try await fixture.writer()
        try await fresh.insertProbe(label: "owner")
        _ = await #expect(throws: StoreFailure.self) { try await stale.insertProbe(label: "first stale") }
        await fresh.release()

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            try await stale.insertProbe(label: "second stale")
        }

        // Assert
        #expect(failure == .fenced(expected: try OwnershipGeneration(1), found: try OwnershipGeneration(2)))
        #expect(try await fixture.labels() == ["owner"])
    }

    /// An immediate acquisition of a store another lease holds fails with `heldBy` and the holder record from the lock
    /// file (pid, role, instance), which diagnostics and the app's hand-off from the agent read (backbone 3.2, 3.3).
    @Test func immediateAcquisitionOfAHeldStoreReportsTheHolderRecord() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let holder = try await fixture.writer(role: .host)

        // Act
        let failure = await #expect(throws: OwnershipFailure.self) {
            _ = try await fixture.acquirer().acquire(fixture.store, as: .app, wait: .immediate)
        }

        // Assert
        guard case .heldBy(.recorded(let identity)) = failure else {
            Issue.record("expected a recorded holder, got \(String(describing: failure))")
            return
        }
        #expect(identity.pid == ProcessInfo.processInfo.processIdentifier)
        #expect(identity.role == .host)
        #expect(identity.instance == .current)
        #expect(holder.generation == (try OwnershipGeneration(1)))
    }

    /// Each acquisition bumps the fencing generation by one, and the next owner's first commit carries the new
    /// generation with commit sequence 1.
    @Test func releasedWriterLetsTheNextAcquisitionBumpTheGeneration() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let first = try await fixture.writer()
        await first.release()

        // Act
        let second = try await fixture.writer()
        let record = try await second.insertProbe(label: "second owner")

        // Assert
        #expect(first.generation == (try OwnershipGeneration(1)))
        #expect(second.generation == (try OwnershipGeneration(2)))
        #expect(record.generation == (try OwnershipGeneration(2)))
        #expect(record.commitSeq == (try CommitSeq(1)))
    }

    /// Releasing a lock frees it even while a child process still references its open file description, as one
    /// spawned while the lock was held does: the next acquisition takes the lock at once instead of failing with
    /// `heldBy` until the child execs or exits (backbone 3.2, F1).
    @Test func releasedLockIsFreeWhileAChildProcessStillSharesItsOpenFile() throws {
        // Arrange
        let url = try TestScratch.newFolder(named: "store").appending(path: "owner.lock")
        let handle = try #require(LockFile.lock(url, wait: .immediate).lockedHandle)
        let descriptor = LockDescriptor(handle)
        let sharer = try OpenFileSharer.start(sharing: handle)
        defer { sharer.stop() }

        // Act
        descriptor.release()
        let next = LockAttemptOutcome(LockFile.lock(url, wait: .immediate))

        // Assert
        #expect(next == .locked)
        #expect(sharer.isRunning)
    }

    /// Acquisition deletes every file under `staging/spill/` after the generation bump, partial or complete, because
    /// spill files belong to the previous owner (backbone 2.1, 3.2 step 4).
    @Test func acquisitionDeletesEverySpillFile() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let paths = fixture.store.paths
        try Data("partial".utf8).write(to: paths.partialSpillFile(.sync))
        try Data("bootstrap".utf8).write(to: paths.spillFile(.bootstrap))
        try Data("intent".utf8).write(to: paths.spillFile(.intent(idBytes: Array(repeating: 7, count: 16))))

        // Act
        let writer = try await fixture.writer()

        // Assert
        #expect(try FileBytes.names(in: paths.spill) == [])
        #expect(writer.generation == (try OwnershipGeneration(1)))
    }

    /// The agent never acquires a store that still awaits its first sync: it fails with `storeNotInitialized` and the
    /// lifecycle stays as it was (backbone 2.6).
    @Test func agentRefusesAStoreAwaitingItsFirstSync() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()

        // Act
        let failure = await #expect(throws: OwnershipFailure.self) {
            _ = try await fixture.acquirer().acquire(fixture.store, as: .agent, wait: .immediate)
        }

        // Assert
        #expect(failure == .storeNotInitialized)
        #expect(try await fixture.readers().read { snapshot throws(StoreFailure) in try snapshot.storeMeta().lifecycle }.value
            == .awaitingFirstSync)
    }

    /// Once the app has marked the store initialized and released it, the agent acquires it and bumps the generation.
    @Test func agentAcquiresOnceTheFirstSyncMarkedTheStoreInitialized() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let app = try await fixture.writer()
        _ = try await app.write(.ownership, context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
        }
        await app.release()

        // Act
        let lease = try await fixture.acquirer().acquire(fixture.store, as: .agent, wait: .immediate)

        // Assert
        #expect(lease.role == .agent)
        #expect(lease.generation == (try OwnershipGeneration(2)))
    }

    /// An `untilReleased` acquisition waits while another lease holds the lock and completes with the next generation
    /// once the holder releases.
    @Test func waitingAcquisitionProceedsWhenTheHolderReleases() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let holder = try await fixture.writer()
        let acquirer = fixture.acquirer()
        let store = fixture.store

        // Act
        async let waited = acquirer.acquire(store, as: .host, wait: .untilReleased).generation
        try await Task.sleep(for: .milliseconds(200))
        await holder.release()
        let generation = try await waited

        // Assert
        #expect(generation == (try OwnershipGeneration(2)))
    }
}
