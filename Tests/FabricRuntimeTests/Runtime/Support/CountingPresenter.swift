import FabricCore
import FabricNotify
import FabricRuntime
import Synchronization

/// A presenter with permission that delivers nothing and records how many requests were added, how often its delivered
/// list was read and how often an owner waited for its adds to be listed; the reads can be held (`listings`), so a
/// reconciler pass waits in its first step.
actor CountingPresenter: NotificationPresenter {
    /// The number of adds.
    private(set) var adds = 0
    /// The reads of the delivered list, and their gate.
    nonisolated let listings = ListingGate()

    /// No adds yet.
    init() {}

    /// Authorized.
    func authorization() async -> PresenterAuthorization {
        .authorized
    }

    /// Already authorized.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .granted
    }

    /// Nothing delivered, once the gate lets the read through; a read cancelled while held fails as unavailable.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        switch await listings.enter() {
        case .passed: return []
        case .cancelled: throw .unavailable(.timedOut)
        }
    }

    /// Counts the add.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        adds += 1
    }

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}

    /// The calls of `awaitListing()`: a yielding owner waiting for the center to list its adds.
    private(set) var listingWaits = 0

    /// Counts the wait; this presenter lists every add at once, so there is nothing to wait for.
    func awaitListing() async {
        listingWaits += 1
    }
}

/// Counts the reads of a presenter's delivered list and holds them on request: while held, every read after the
/// first `passed` waits until `open()` or until its task is cancelled.
final class ListingGate: Sendable {
    /// The count and the hold.
    private let state = Mutex(ListingGateState())
    /// Woken by each read.
    private let listed = WakeSignal()
    /// Woken when the hold ends.
    private let opened = WakeSignal()

    /// An open gate with no reads.
    init() {}

    /// The reads so far.
    var count: Int {
        state.withLock { $0.count }
    }

    /// Holds every later read once `passed` reads have gone through.
    func hold(after passed: Int) {
        state.withLock { $0.hold = .held(after: passed) }
    }

    /// Lets every held and later read through.
    func open() {
        state.withLock { $0.hold = .open }
        opened.notify()
    }

    /// Returns once at least `reads` reads started.
    func waitForReads(_ reads: Int) async {
        while count < reads {
            let generation = listed.generation
            if count >= reads {
                return
            }
            await listed.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// One read: counted, then held while the gate holds it.
    func enter() async -> ListingPassage {
        let number = state.withLock { state -> Int in
            state.count += 1
            return state.count
        }
        listed.notify()
        while isHeld(number) {
            let generation = opened.generation
            if !isHeld(number) {
                break
            }
            await opened.wait(since: generation)
            if Task.isCancelled {
                return .cancelled
            }
        }
        return .passed
    }

    /// Whether read `number` waits now.
    private func isHeld(_ number: Int) -> Bool {
        state.withLock { state in
            guard case .held(let passed) = state.hold else {
                return false
            }
            return number > passed
        }
    }
}

/// How a read went through a `ListingGate`.
enum ListingPassage: Sendable, Equatable {
    /// It went through.
    case passed
    /// Its task was cancelled while it was held.
    case cancelled
}

/// The state of a `ListingGate`.
private struct ListingGateState {
    /// The reads so far.
    var count = 0
    /// Whether reads wait.
    var hold = ListingHold.open
}

/// Whether a `ListingGate` holds reads.
private enum ListingHold {
    /// Reads pass.
    case open
    /// Reads after the first `after` wait.
    case held(after: Int)
}
