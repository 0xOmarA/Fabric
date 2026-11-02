import FabricCore
@testable import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// `owner.lock` of an account whose directory the logout journal retired (backbone 3.2, EI 1.11): the journal's wipe
/// moves `accounts/<AccountKey>/` to its tombstone under the lock, and a lock taken after that, by a process that came
/// late or one that waited for the wipe's lock, never brings the directory back. The acquisition fails
/// `accountDirectoryMissing` and holds nothing; the lock of the tombstone it may have waited on is given back.
@Suite(.scratchDirectory)
struct RetiredDirectoryLockTests {
    /// An acquisition that starts after the directory left its place creates neither the directory nor the lock file,
    /// whichever role asks and however it waits.
    @Test(arguments: [ProcessRole.app, .agent, .host], [LockWait.immediate, .untilReleased])
    func acquisitionAfterTheDirectoryWasRetiredCreatesNothing(role: ProcessRole, wait: LockWait) async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        try retire(fixture)

        // Act
        let failure = await #expect(throws: OwnershipFailure.self) {
            _ = try await fixture.acquirer().acquire(fixture.store, as: role, wait: wait)
        }

        // Assert
        #expect(failure == .accountDirectoryMissing)
        #expect(FilePresence.of(fixture.store.paths.directory) == .absent)
    }

    /// An acquisition that waits while the holder retires the directory, as a second process's wipe lease waits for
    /// the first process's wipe, fails `accountDirectoryMissing` once the holder lets go: the directory stays gone and
    /// the tombstone's lock is free. The acquisition opens the lock file before or after the retirement as the threads
    /// run; either way the result is the same, and `aLockOpenedBeforeTheRetirementIsGivenBack` pins the first order.
    @Test func acquisitionWaitingWhileTheHolderRetiresTheDirectoryFailsOnceItLetsGo() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let holder = try await fixture.writer(role: .app)
        let activity = Activity.tracked()
        let acquirer = fixture.acquirer()
        let store = fixture.store
        let waiter = activity.root("test.acquire") { () async -> OwnershipFailure? in
            do throws(OwnershipFailure) {
                _ = try await acquirer.acquire(store, as: .host, wait: .untilReleased)
                return nil
            } catch {
                return error
            }
        }
        await activity.quiescent()

        // Act
        let tombstone = try retire(fixture)
        await holder.release()
        let failure = await waiter.value

        // Assert
        #expect(failure == .accountDirectoryMissing)
        #expect(FilePresence.of(fixture.store.paths.directory) == .absent)
        #expect(LockAttemptOutcome(LockFile.lock(tombstone.appending(path: "owner.lock"), wait: .immediate)) == .locked)
    }

    /// The lock file opened while the directory was still at its path, then locked after the directory left it: the
    /// lock is the tombstone's, so it is given back at once and the attempt reports the missing folder; nothing is
    /// created at the account's path.
    @Test func aLockOpenedBeforeTheRetirementIsGivenBack() throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let url = fixture.store.paths.ownerLock
        let handle = try #require(try LockFile.open(url))
        let tombstone = try retire(fixture)

        // Act
        let attempt = LockAttemptOutcome(try LockFile.lock(handle, at: url, wait: .immediate))

        // Assert
        #expect(attempt == .folderMissing)
        #expect(FilePresence.of(fixture.store.paths.directory) == .absent)
        #expect(LockAttemptOutcome(LockFile.lock(tombstone.appending(path: "owner.lock"), wait: .immediate)) == .locked)
    }

    /// A lock file whose folder is there is created when missing and locked, as for a store whose `owner.lock` was
    /// never taken.
    @Test func aMissingLockFileInAPresentFolderIsCreatedAndLocked() throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let url = fixture.store.paths.ownerLock
        try? FileManager.default.removeItem(at: url)

        // Act
        let attempt = LockAttemptOutcome(LockFile.lock(url, wait: .immediate))

        // Assert
        #expect(attempt == .locked)
        #expect(FilePresence.of(url) == .present)
    }

    /// Moves the fixture's account directory to its tombstone in one rename, as the logout journal's wipe does, and
    /// returns the tombstone.
    @discardableResult
    private func retire(_ fixture: StoreFixture) throws -> URL {
        let tombstone = fixture.root.accounts.appending(path: ".wipe-" + fixture.account.rawValue, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: fixture.store.paths.directory, to: tombstone)
        return tombstone
    }
}
