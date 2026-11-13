import FabricCore
import FabricStore
import FabricTestTime
import Synchronization
import Testing

/// A rig member's settle and the owner locks it is blocked on (backbone 3.7, docs/TESTING.md 2 "Processes"): members of
/// an in-process rig are identities of one process, so a wait at `FileLeaseAcquirer.holderWaitSource` counts as one only
/// another member ends while another identity holds the lock (`OwnerLockBook`), and as the member's own work while
/// the member itself holds it or no identity does any more.
struct RigOwnerLockSettleTests {
    /// A member's task blocked on an owner lock: settled while another member holds the lock; active while the member's
    /// own other task holds it, and its settle then returns only once the lock was let go and the blocked task went on.
    @Test(arguments: [LockHolding.otherMember, .sameMember])
    func aMemberBlockedOnALockItHoldsItselfIsActiveUntilItsWaitEnds(_ holding: LockHolding) async throws {
        // Arrange
        let book = OwnerLockBook()
        let time = ManualTimeSource()
        let member = ProcessIdentity(pid: 101, instance: .drawn())
        let other = ProcessIdentity(pid: 202, instance: .drawn())
        let path = "/rig/accounts/a/owner.lock"
        book.held(path, by: holding == .sameMember ? member : other)
        let lockWait = BlockedLockWait()
        let ticket = book.waitBegan(for: path, by: member)
        time.activity.root("member.acquire") {
            await lockWait.block()
            book.waitEnded(ticket)
        }
        _ = await time.activity.quiescent(waitingOnlyOn: [FileLeaseAcquirer.holderWaitSource])
        let settling = RigMemberSettling(time: time, identity: member, book: book)

        // Act
        let whileBlocked = settling.reading.state
        let settle = Task { await settling.settleAlone() }
        book.released(path)
        lockWait.end()
        let end = await settle.value
        await time.settle()
        let afterwards = settling.reading.state

        // Assert
        #expect(whileBlocked == (holding == .sameMember ? .active : .settled))
        #expect(end == .reached)
        #expect(afterwards == .settled)
        #expect(book.waits(of: member).isEmpty)
        #expect(time.activity.snapshot?.live == 0)
    }
}

/// Who holds the lock a member waits for in `RigOwnerLockSettleTests`.
enum LockHolding: Sendable, CustomTestStringConvertible {
    /// Another member.
    case otherMember
    /// Another task of the waiting member.
    case sameMember

    /// The holding, as the test list shows it.
    var testDescription: String {
        switch self {
        case .otherMember: "another member holds the lock"
        case .sameMember: "the member's own task holds the lock"
        }
    }
}

/// A blocking lock wait as an acquisition waits: an external wait at `FileLeaseAcquirer.holderWaitSource`, ended by the
/// test as the holder's release ends a `flock`.
private final class BlockedLockWait: Sendable {
    /// The waiting task's resumer, once it waits.
    private let waiting = ResumerSlot()

    /// Waits until `end()`.
    func block() async {
        await ExternalWait.wait(on: FileLeaseAcquirer.holderWaitSource) { (resumer: TrackedResumer<Void, Never>) in
            waiting.keep(resumer)
        }
    }

    /// Ends the wait, at once or as soon as it starts.
    func end() {
        waiting.resume()
    }
}

/// Where a wait's resumer is kept until the test ends it.
private final class ResumerSlot: Sendable {
    /// The resumer, or whether the wait was ended before it started.
    private let state = Mutex(ResumerSlotState.empty)

    /// Keeps `resumer`, or resumes it at once when the wait was ended first.
    func keep(_ resumer: TrackedResumer<Void, Never>) {
        let endedFirst = state.withLock { state -> Bool in
            guard case .ended = state else {
                state = .kept(resumer)
                return false
            }
            return true
        }
        if endedFirst {
            resumer.resume(returning: ())
        }
    }

    /// Resumes the kept resumer, or marks the wait ended.
    func resume() {
        let kept = state.withLock { state -> TrackedResumer<Void, Never>? in
            defer { state = .ended }
            guard case .kept(let resumer) = state else {
                return nil
            }
            return resumer
        }
        kept?.resume(returning: ())
    }
}

/// Where a resumer slot stands.
private enum ResumerSlotState {
    /// No wait yet.
    case empty
    /// The waiting task's resumer.
    case kept(TrackedResumer<Void, Never>)
    /// Ended.
    case ended
}
