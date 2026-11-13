package import FabricCore
internal import Synchronization

/// The account stores' owner locks of this process (`owner.lock`, backbone 3.2): which identity holds each lock this
/// process took, and which identity is blocked in a `flock` waiting for one.
///
/// A blocked acquisition waits at one external source, `FileLeaseAcquirer.holderWaitSource`, whoever holds the lock.
/// For a process that is one process, that is a wait only another process ends. An in-process test rig runs several
/// members as identities of one process (`RuntimeEnvironment.process`), and there the same source covers a lock that
/// another member holds, one that another task of the waiting member holds, and one released a moment ago whose waiter's
/// `flock` has not returned yet: only the first is a wait no task of the member ends. The book tells them apart. A lock is
/// booked as released before it is unlocked, and a wait leaves the book only after its task counts as busy again, so
/// at no moment does a wait that is about to end read as one another holder ends. Every change notifies `changes`.
///
/// ```swift
/// let blocked = OwnerLockBook.process.waits(of: member.identity)
/// let onlyOthersEndThem = blocked.allSatisfy { if case .other = $0.holder { true } else { false } }
/// ```
///
/// Only a debug build keeps it (`kept`): the shipped app runs one identity per process, nothing in it reads the book, so
/// a release build books no lock and lists no wait.
package final class OwnerLockBook: Sendable {
    /// The book of this process.
    package static let process = OwnerLockBook()

    /// The book this build keeps: the process's in a debug build (tests, the in-process rig), none in a release build.
    package static var kept: OwnerLockBook? {
        #if DEBUG
            kept(in: .debug)
        #else
            kept(in: .release)
        #endif
    }

    /// The book a build of `configuration` keeps: the process's in a debug build, none in a release build.
    package static func kept(in configuration: CrashPointBuild) -> OwnerLockBook? {
        switch configuration {
        case .debug: process
        case .release: nil
        }
    }

    /// The holders and the blocked waits.
    private let state = Mutex(OwnerLockBookState())
    /// Notified at every change of the book.
    package let changes = WakeSignal()

    /// An empty book; the process's is `process`, and a test of a reader of the book scripts one of its own.
    package init() {}

    /// `holder` locked the owner lock at `path`.
    package func held(_ path: String, by holder: ProcessIdentity) {
        state.withLock { $0.holders[path] = holder }
        changes.notify()
    }

    /// The owner lock at `path` is about to be unlocked.
    package func released(_ path: String) {
        state.withLock { _ = $0.holders.removeValue(forKey: path) }
        changes.notify()
    }

    /// `waiter` is about to block until the owner lock at `path` is free; the ticket ends the wait.
    package func waitBegan(for path: String, by waiter: ProcessIdentity) -> Int {
        let ticket = state.withLock { state in
            state.lastTicket += 1
            state.waits[state.lastTicket] = BookedWait(path: path, waiter: waiter)
            return state.lastTicket
        }
        changes.notify()
        return ticket
    }

    /// The wait of `ticket` ended: its task runs again.
    package func waitEnded(_ ticket: Int) {
        state.withLock { _ = $0.waits.removeValue(forKey: ticket) }
        changes.notify()
    }

    /// The owner locks `waiter` is blocked on now, each with who holds it, oldest wait first.
    package func waits(of waiter: ProcessIdentity) -> [OwnerLockWait] {
        state.withLock { state in
            state.waits.sorted { $0.key < $1.key }.map(\.value).filter { $0.waiter == waiter }.map { wait in
                let holder: OwnerLockHolder =
                    switch state.holders[wait.path] {
                    case .none: .none
                    case .some(waiter): .itself
                    case .some(let other): .other(other)
                    }
                return OwnerLockWait(path: wait.path, holder: holder)
            }
        }
    }
}

/// An owner lock an identity is blocked on, and who holds it.
package struct OwnerLockWait: Sendable, Equatable {
    /// The lock file's path.
    package let path: String
    /// Who holds it now.
    package let holder: OwnerLockHolder

    /// The wait for the lock at `path`, held by `holder`.
    package init(path: String, holder: OwnerLockHolder) {
        self.path = path
        self.holder = holder
    }
}

/// Who holds an owner lock an identity waits for, as the book of its process knows.
package enum OwnerLockHolder: Sendable, Equatable {
    /// Another identity of this process (another member of an in-process rig).
    case other(ProcessIdentity)
    /// The waiting identity itself: another of its tasks holds the lock.
    case itself
    /// No identity of this process: the lock was released and the wait is about to end, or another process holds it.
    case none
}

/// The book's contents.
private struct OwnerLockBookState {
    /// The holder of each owner lock this process holds, by path.
    var holders: [String: ProcessIdentity] = [:]
    /// The blocked waits, by ticket.
    var waits: [Int: BookedWait] = [:]
    /// The last ticket handed out.
    var lastTicket = 0
}

/// One blocked wait.
private struct BookedWait {
    /// The lock file waited for.
    let path: String
    /// Who waits.
    let waiter: ProcessIdentity
}
