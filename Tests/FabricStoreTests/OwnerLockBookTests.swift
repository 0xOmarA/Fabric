import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The process's book of owner locks (backbone 3.2, 3.7): an acquisition blocked on a store's `owner.lock` is booked
/// with the identity that holds the lock, the waiter itself when another of its tasks holds it, so an in-process rig can
/// tell a wait only another member ends from one its own member ends; the wait leaves the book once the lock is taken.
@Suite(.scratchDirectory)
struct OwnerLockBookTests {
    /// One identity holds the store's lock and a task of `waiter` blocks on it: while blocked, the book lists the wait
    /// with its holder as the identities say (the waiter itself, or the other identity); once the holder lets go, the
    /// waiter owns the store and the book lists no wait of it.
    @Test(arguments: [LockContest.sameIdentity, .otherIdentity])
    func aBlockedAcquisitionIsBookedWithWhoHoldsItsLockUntilItTakesIt(_ contest: LockContest) async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let store = fixture.store
        let modules = fixture.modules
        let holder = ProcessIdentity(pid: 4_242, instance: .drawn())
        let waiter = contest == .sameIdentity ? holder : ProcessIdentity(pid: 4_343, instance: .drawn())
        let activity = Activity.tracked()
        let lease = try await FileLeaseAcquirer(modules: modules, process: holder).acquire(store, as: .app, wait: .immediate)
        let acquisition = activity.throwingRoot("test.acquire") {
            try await FileLeaseAcquirer(modules: modules, process: waiter).acquire(store, as: .host, wait: .untilReleased).generation
        }
        _ = await activity.quiescent(waitingOnlyOn: [FileLeaseAcquirer.holderWaitSource])

        // Act
        let blocked = OwnerLockBook.process.waits(of: waiter)
        _ = consume lease
        _ = try await acquisition.value
        let afterwards = OwnerLockBook.process.waits(of: waiter)

        // Assert
        let path = store.paths.ownerLock.path(percentEncoded: false)
        let expected: OwnerLockHolder = contest == .sameIdentity ? .itself : .other(holder)
        #expect(blocked == [OwnerLockWait(path: path, holder: expected)])
        #expect(afterwards.isEmpty)
    }
}

extension OwnerLockBookTests {
    /// A debug build keeps the process's book, which the in-process rig reads; a release build, the shipped app's,
    /// keeps none, so it books no lock and lists no wait.
    @Test func onlyADebugBuildKeepsTheBook() {
        // Arrange
        let process = OwnerLockBook.process

        // Act
        let debug = OwnerLockBook.kept(in: .debug)
        let release = OwnerLockBook.kept(in: .release)

        // Assert
        #expect(debug === process)
        #expect(OwnerLockBook.kept === process)
        #expect(release == nil)
    }
}

/// Who blocks on a lock in `OwnerLockBookTests`.
enum LockContest: Sendable, CustomTestStringConvertible {
    /// Another task of the identity that holds the lock.
    case sameIdentity
    /// Another identity of the process.
    case otherIdentity

    /// The contest, as the test list shows it.
    var testDescription: String {
        switch self {
        case .sameIdentity: "same identity"
        case .otherIdentity: "other identity"
        }
    }
}
