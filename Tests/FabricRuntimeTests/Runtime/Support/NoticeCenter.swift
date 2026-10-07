import FabricCore
import FabricNotify
import Foundation

/// A presenter double for the health-notice tests: a delivered list keyed by identifier with each notification's
/// marker, every add and removal recorded, a settable permission whose reads are counted, adds that can be made to
/// fail, listings that can be held (each takes its snapshot when called and returns it when released, so a test sees
/// whether two passes list at once), and a wait for a number of adds so a test synchronises on the add itself.
actor NoticeCenter: NotificationPresenter {
    /// What is delivered, by identifier.
    private var deliveredRequests: [NotificationIdentifier: PresenterRequest] = [:]
    /// Every add, oldest first.
    private(set) var adds: [PresenterRequest] = []
    /// Every removed identifier, oldest first.
    private(set) var removals: [NotificationIdentifier] = []
    /// How many times the delivered list was read.
    private(set) var listings = 0
    /// The permission.
    private var permission = PresenterAuthorization.authorized
    /// Whether adds fail.
    private var addOutcome = AddOutcome.succeed
    /// Callers waiting for a number of adds.
    private var waiters: [UUID: NoticeWaiter] = [:]
    /// How many times the permission was read.
    private(set) var authorizationReads = 0
    /// Whether listings return at once or wait for `releaseListings()`.
    private var listingGate = NoticeListingGate.open
    /// Listings waiting for `releaseListings()`.
    private var heldListings: [CheckedContinuation<Void, Never>] = []
    /// The most listings that waited at the same time.
    private(set) var mostListingsAtOnce = 0

    /// An empty, authorized center.
    init() {}

    /// The permission; counts the read.
    func authorization() async -> PresenterAuthorization {
        authorizationReads += 1
        return permission
    }

    /// Already decided.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        permission == .authorized ? .granted : .notGranted
    }

    /// The delivered list as it is when called, returned at once or, while listings are held, once released.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        listings += 1
        let snapshot = deliveredRequests.values.map { DeliveredNotification(identifier: $0.identifier, marker: $0.marker) }
        if case .held = listingGate {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                heldListings.append(continuation)
                mostListingsAtOnce = max(mostListingsAtOnce, heldListings.count)
            }
        }
        return snapshot
    }

    /// Makes later listings wait for `releaseListings()`.
    func holdListings() {
        listingGate = .held
    }

    /// Lets every waiting and later listing return.
    func releaseListings() {
        listingGate = .open
        let released = heldListings
        heldListings = []
        released.forEach { $0.resume() }
    }

    /// How many listings wait now.
    var waitingListings: Int {
        heldListings.count
    }

    /// Records the add, or fails as configured.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        if case .fail = addOutcome {
            throw .unavailable(.timedOut)
        }
        deliveredRequests[request.identifier] = request
        adds.append(request)
        let due = waiters.filter { $0.value.count <= adds.count }
        due.keys.forEach { waiters[$0] = nil }
        due.values.forEach { $0.continuation.resume() }
    }

    /// Records and applies the removal.
    func remove(_ identifiers: [NotificationIdentifier]) async {
        removals += identifiers
        identifiers.forEach { deliveredRequests[$0] = nil }
    }

    /// Sets the permission.
    func setAuthorization(_ value: PresenterAuthorization) {
        permission = value
    }

    /// Makes adds fail or succeed.
    func setAdds(_ outcome: AddOutcome) {
        addOutcome = outcome
    }

    /// The identifiers delivered now, sorted.
    var deliveredIdentifiers: [String] {
        deliveredRequests.keys.map(\.rawValue).sorted()
    }

    /// Returns once `count` adds were made, or when the calling task is cancelled (a test's time limit), so a missing
    /// add fails the test instead of hanging it.
    func addsReached(_ count: Int) async {
        let ticket = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard adds.count < count, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiters[ticket] = NoticeWaiter(count: count, continuation: continuation)
            }
        } onCancel: {
            Task { await self.release(ticket) }
        }
    }

    /// Resumes and forgets the waiter of `ticket`, if it still waits.
    private func release(_ ticket: UUID) {
        waiters.removeValue(forKey: ticket)?.continuation.resume()
    }
}

/// Whether the center's listings return at once.
private enum NoticeListingGate {
    /// They return at once.
    case open
    /// They wait for a release.
    case held
}

/// Whether the center's adds succeed.
enum AddOutcome: Sendable {
    /// They succeed.
    case succeed
    /// They fail as unavailable.
    case fail
}

/// A caller waiting for a number of adds.
private struct NoticeWaiter {
    /// The count it waits for.
    let count: Int
    /// How to wake it.
    let continuation: CheckedContinuation<Void, Never>
}
