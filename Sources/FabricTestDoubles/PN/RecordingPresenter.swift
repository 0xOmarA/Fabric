package import FabricCore
package import FabricNotify
internal import FabricTestStore

/// A `NotificationPresenter` that records into a `SharedNotificationCenter` instead of UserNotifications (PN 4.1,
/// 4.3, 4.4): every presenter over one center lists and removes the same notifications and reads one permission,
/// which models the single bundle identifier of both roles.
///
/// Controls a test or `FabricHost` drives:
///
/// | Control | Models |
/// |---------|--------|
/// | `SharedNotificationCenter.dismiss` | the user removing a notification, a summary or a ring banner |
/// | `SharedNotificationCenter.setAuthorization` | the permission in System Settings, with time spent in each state |
/// | `answerRequests(with:)` | the user's answer to the prompt |
/// | `holdNextListing()` | a delay between the delivered list and the store read, with decisions committing in it |
/// | `holdNextAuthorizationRead()` | a delay between the reconciler's store read and its payload read, with decisions committing in it |
/// | `holdNextAdd()` | a slow add: decisions commit after the OS was given a revision and before the pass records it |
/// | `failAdds(_:)`, `refuse(_:)`, `failListings(_:)` | presenter rejection and a long presenter failure |
/// | `holdOffListing(_:)`, `list(_:)` | an add macOS lists some time after it completed; `awaitListing()` waits for it |
/// | `listing: .codeIdentityBoundList` | a rebuilt app that lists nothing of the previous build (W0-6, other outcome) |
/// | `center.afterAdd` (`afterAdd`, a crash point) | a process that dies, or an add that reports a failure, after the center recorded the add |
///
/// The center outlives a simulated kill, as the system's notification center outlives a process: every call from a
/// crash-world incarnation that is no longer alive (`CrashWorld.current`) is dropped, as a dead process's calls never
/// arrive (docs/TESTING.md "Crash injection"). A crash matrix over the poster (PN-S4) halts at `center.afterAdd`
/// after each add the center recorded and before the reconciler learns of it; a `fail` rule there makes that add
/// report `unavailable` although the center holds it.
///
/// ```swift
/// let center = SharedNotificationCenter()
/// let presenter = RecordingPresenter(center: center, build: BuildStamp(bytes: [1]), label: "agent")
/// let hold = await presenter.holdNextListing()
/// ```
package actor RecordingPresenter: NotificationPresenter {
    /// The boundary after the center recorded an add and before `add(_:)` returns (PN 4.3's kill points, seen from
    /// the presenter).
    package static let afterAdd = CrashPoint("center.afterAdd")

    /// The center.
    package nonisolated let center: SharedNotificationCenter
    /// The build this presenter adds as.
    package nonisolated let build: BuildStamp
    /// The label recorded with its operations.
    package nonisolated let label: String
    /// Whether it lists the notifications of every build or only of its own.
    private let listing: DeliveredListMode
    /// The hold the next listing waits on.
    private var nextHold: ListingHold?
    /// The hold the next permission read waits on.
    private var authorizationHold: ListingHold?
    /// The hold the next add waits on.
    private var addHold: ListingHold?
    /// Adds still to fail, oldest first.
    private var addFailures: [PresenterFailure] = []
    /// Listings still to fail.
    private var listingFailures: [PresenterFailure] = []
    /// Identifiers whose adds are refused as invalid.
    private var refused: Set<NotificationIdentifier> = []
    /// How the user answers a permission prompt.
    private var answer = PromptAnswer.allow
    /// The requests this presenter made.
    private var requests = 0
    /// The adds this presenter made.
    private var addCount = 0
    /// Callers of `addsReached` waiting for a count.
    private var addWaiters: [AddWaiter] = []
    /// The adds made before each `awaitListing()` call, in order: what a yielding owner waited to see listed.
    package private(set) var listingWaits: [Int] = []
    /// Notifications the center holds that this presenter's listing leaves out, as macOS leaves out an add it has not
    /// finished processing.
    private var notListedYet: Set<NotificationIdentifier> = []
    /// Callers of `awaitListing()` waiting for what the listing leaves out to be listed.
    private var listingWaiters: [TrackedResumer<Void, Never>] = []

    /// A presenter over `center` adding as `build`, listing as `listing`.
    package init(center: SharedNotificationCenter, build: BuildStamp, label: String, listing: DeliveredListMode = .shared) {
        self.center = center
        self.build = build
        self.label = label
        self.listing = listing
    }

    /// The center's permission; waits on a hold, after reading it, when one is set.
    package func authorization() async -> PresenterAuthorization {
        let value = (try? center.listing().authorization) ?? .notDetermined
        if let hold = authorizationHold {
            authorizationHold = nil
            await hold.pause()
        }
        return value
    }

    /// Records the request and applies the configured answer while the permission is `notDetermined`.
    package func requestAuthorization() async -> AuthorizationRequestOutcome {
        guard Self.callerIsAlive else {
            return .failed
        }
        requests += 1
        do {
            try center.append(.request(presenter: label))
            let current = try center.listing().authorization
            guard case .notDetermined = current else {
                return current == .authorized ? .granted : .notGranted
            }
            switch answer {
            case .allow:
                try center.setAuthorization(.authorized)
                return .granted
            case .deny:
                try center.setAuthorization(.denied)
                return .notGranted
            case .fail:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    /// The delivered list (only this build's adds under `codeIdentityBoundList`); waits on a hold when one is set.
    package func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        guard Self.callerIsAlive else {
            throw .unavailable(.centerError)
        }
        if !listingFailures.isEmpty {
            throw listingFailures.removeFirst()
        }
        let listing: CenterListing
        do {
            listing = try center.listing()
        } catch {
            throw .unavailable(.centerError)
        }
        var list: [DeliveredNotification] = []
        list.reserveCapacity(listing.delivered.count)
        for notification in listing.delivered where isListed(notification) && !notListedYet.contains(notification.identifier) {
            list.append(DeliveredNotification(identifier: notification.identifier, marker: notification.marker))
        }
        if let hold = nextHold {
            nextHold = nil
            await hold.pause()
        }
        return list
    }

    /// Records the add, unless a failure or refusal is configured, then reaches `center.afterAdd`: an armed `fail`
    /// rule makes the recorded add report `unavailable`.
    package func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        guard Self.callerIsAlive else {
            throw .unavailable(.centerError)
        }
        if refused.contains(request.identifier) {
            throw .refused(.invalidRequest)
        }
        if !addFailures.isEmpty {
            throw addFailures.removeFirst()
        }
        do {
            try center.append(.add(request, build: build, presenter: label))
        } catch {
            throw .unavailable(.centerError)
        }
        addCount += 1
        let due = addWaiters.filter { $0.count <= addCount }
        addWaiters.removeAll { $0.count <= addCount }
        due.forEach { $0.resumer.resume(returning: ()) }
        if case .fail = Self.afterAdd.reach() {
            throw .unavailable(.centerError)
        }
        if let hold = addHold {
            addHold = nil
            await hold.pause()
        }
    }

    /// Leaves `identifier` out of this presenter's listing until `list(_:)`, as macOS leaves out an add it has not
    /// finished processing.
    package func holdOffListing(_ identifier: NotificationIdentifier) {
        notListedYet.insert(identifier)
    }

    /// Lists `identifier` again; once nothing is left out, the callers of `awaitListing()` return.
    package func list(_ identifier: NotificationIdentifier) {
        notListedYet.remove(identifier)
        if notListedYet.isEmpty {
            let waiters = listingWaiters
            listingWaiters = []
            waiters.forEach { $0.resume(returning: ()) }
        }
    }

    /// Records the wait, then returns once the listing leaves nothing out (`holdOffListing(_:)` models an add macOS has
    /// not listed yet; without one this center lists every add as it completes), or when the caller is cancelled. The
    /// wait is a tracked wait (backbone 3.7): `list(_:)` wakes it.
    package func awaitListing() async {
        listingWaits.append(addCount)
        guard !notListedYet.isEmpty else {
            return
        }
        await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
            listingWaiters.append(resumer)
        }
    }

    /// Returns once this presenter has made `count` adds: the signal a test waits on while the reconciler runs its
    /// own loop. The wait is a tracked wait (backbone 3.7): the add that makes the count wakes it.
    package func addsReached(_ count: Int) async {
        guard addCount < count else {
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            addWaiters.append(AddWaiter(count: count, resumer: resumer))
        }
    }

    /// Records the removal of the listed identifiers among `identifiers`. It asks the center which of them are
    /// delivered rather than listing every delivered notification (a reconciler removes a few identifiers while
    /// thousands are delivered); only a presenter listing its own build's notifications reads the full list.
    package func remove(_ identifiers: [NotificationIdentifier]) async {
        guard Self.callerIsAlive, let delivered = try? center.delivered(among: identifiers) else {
            return
        }
        let removable: [NotificationIdentifier]
        switch listing {
        case .shared:
            removable = delivered
        case .codeIdentityBoundList:
            guard let listing = try? center.listing() else {
                return
            }
            let listed = Set(listing.delivered.filter(isListed).map(\.identifier))
            removable = delivered.filter { listed.contains($0) }
        }
        guard !removable.isEmpty else {
            return
        }
        try? center.append(.remove(removable, presenter: label))
    }

    /// Makes the next `delivered()` wait, after it read the list and before it returns, until the hold is released.
    package func holdNextListing() -> ListingHold {
        let hold = ListingHold()
        nextHold = hold
        return hold
    }

    /// Makes the next `authorization()` wait, after it read the permission and before it returns, until the hold is
    /// released: the reconciler reads the permission between its live-row snapshot and the read of its adds'
    /// payloads, so a test can commit decisions in that window.
    package func holdNextAuthorizationRead() -> ListingHold {
        let hold = ListingHold()
        authorizationHold = hold
        return hold
    }

    /// Makes the next `add(_:)` wait, after the center recorded it and before it returns, until the hold is released:
    /// the reconciler records its adds after the presenter returned, so a test can commit a decision on a row whose
    /// revision the OS was already given and the pass has not recorded yet (CR-W7-12).
    package func holdNextAdd() -> ListingHold {
        let hold = ListingHold()
        addHold = hold
        return hold
    }

    /// Makes the next adds fail with `failures`, in order.
    package func failAdds(_ failures: [PresenterFailure]) {
        addFailures = failures
    }

    /// Makes the next listings fail with `failures`, in order.
    package func failListings(_ failures: [PresenterFailure]) {
        listingFailures = failures
    }

    /// Refuses every add of `identifier` as invalid.
    package func refuse(_ identifier: NotificationIdentifier) {
        refused.insert(identifier)
    }

    /// Sets how the user answers the next prompt.
    package func answerRequests(with answer: PromptAnswer) {
        self.answer = answer
    }

    /// The permission requests this presenter made.
    package var requestCount: Int {
        requests
    }

    /// Whether the caller is outside every crash world or in an incarnation that is still alive: a dead incarnation's
    /// calls never reach the center.
    private static var callerIsAlive: Bool {
        CrashWorld.current?.isAlive ?? true
    }

    /// Whether this presenter lists a delivered notification.
    private func isListed(_ notification: ListedNotification) -> Bool {
        switch listing {
        case .shared: true
        case .codeIdentityBoundList: notification.build == build
        }
    }
}

/// A caller waiting for a number of adds.
private struct AddWaiter {
    /// The count it waits for.
    let count: Int
    /// How to wake it.
    let resumer: TrackedResumer<Void, Never>
}

/// How the user answers a permission prompt.
package enum PromptAnswer: Sendable, Equatable {
    /// Allow.
    case allow
    /// Don't Allow.
    case deny
    /// The request fails (no prompt).
    case fail
}

/// A pause of one `delivered()`, `authorization()` or `add(_:)` call between its effect and its return, so a test can
/// commit decisions between two steps of the reconciler (PN-T13). Both waits are tracked streams (backbone 3.7): the
/// paused reconciler is idle while it waits for `release()`, so a manual clock's `settle()` returns with it held.
package final class ListingHold: Sendable {
    /// Signalled when the listing pauses.
    private let reachedStream: TrackedStream<Void>
    /// Feeds `reachedStream`.
    private let reachedFeed: TrackedStream<Void>.Continuation
    /// Signalled by `release()`.
    private let releaseStream: TrackedStream<Void>
    /// Feeds `releaseStream`.
    private let releaseFeed: TrackedStream<Void>.Continuation

    /// A hold not yet reached.
    init() {
        let reached = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        reachedStream = reached.stream
        reachedFeed = reached.continuation
        releaseStream = release.stream
        releaseFeed = release.continuation
    }

    /// Returns once the listing paused.
    package func reached() async {
        for await _ in reachedStream {
            return
        }
    }

    /// Lets the listing return.
    package func release() {
        releaseFeed.yield(())
    }

    /// Pauses the listing until released.
    func pause() async {
        reachedFeed.yield(())
        for await _ in releaseStream {
            return
        }
    }
}
