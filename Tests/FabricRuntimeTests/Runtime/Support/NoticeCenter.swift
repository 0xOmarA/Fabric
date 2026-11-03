import FabricCore
import FabricNotify
import FabricTestTime
import Foundation

/// A presenter double for the health-notice tests: a delivered list keyed by identifier with each notification's
/// marker, every add and removal recorded, a settable permission whose reads are counted, adds that can be made to
/// fail, listings that can be held (each takes its snapshot when called and returns it when released, so a test sees
/// whether two passes list at once), and a wait for a number of adds so a test synchronises on the add itself. Both
/// waits are tracked (`ClockFreeLatch`, `CountWaiters`): a pass held at a listing is idle to its manual clock's
/// `settle()`, and a test waiting for an add is resumed by the add, never by a deadline (docs/TESTING.md 2).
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
    /// The adds so far, for the callers waiting for a number of them.
    private let addCount = CountWaiters()
    /// How many times the permission was read.
    private(set) var authorizationReads = 0
    /// The gate every listing passes after taking its snapshot: open unless the test holds listings.
    private let listingGate = ClockFreeLatch()
    /// The listings between their snapshot and their return now.
    private var listingsInProgress = 0
    /// The most listings that were in progress at the same time.
    private(set) var mostListingsAtOnce = 0

    /// An empty, authorized center whose listings return at once.
    init() {
        listingGate.open()
    }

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
        listingsInProgress += 1
        mostListingsAtOnce = max(mostListingsAtOnce, listingsInProgress)
        let snapshot = deliveredRequests.values.map { DeliveredNotification(identifier: $0.identifier, marker: $0.marker) }
        await listingGate.pass()
        listingsInProgress -= 1
        return snapshot
    }

    /// Makes later listings wait for `releaseListings()`.
    nonisolated func holdListings() {
        listingGate.close()
    }

    /// Lets every waiting and later listing return.
    nonisolated func releaseListings() {
        listingGate.open()
    }

    /// Returns once at least `count` listings wait at the hold.
    nonisolated func untilListingsHeld(_ count: Int) async {
        await listingGate.untilHeld(atLeast: count)
    }

    /// Records the add, or fails as configured.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        if case .fail = addOutcome {
            throw .unavailable(.timedOut)
        }
        deliveredRequests[request.identifier] = request
        adds.append(request)
        addCount.increment()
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

    /// Returns once `count` adds were made, or when the calling task is cancelled; a missing add leaves the test
    /// waiting, which the runner's no-progress watchdog reports with this wait.
    nonisolated func addsReached(_ count: Int) async {
        await addCount.wait(atLeast: count)
    }
}

/// Whether the center's adds succeed.
enum AddOutcome: Sendable {
    /// They succeed.
    case succeed
    /// They fail as unavailable.
    case fail
}
