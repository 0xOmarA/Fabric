internal import Synchronization

/// Whether the view a subscription is for still wants it when the subscription reaches the repository: a timeline row
/// that goes (scrolled out of range, its conversation closed) while its follow's subscription is on its way, or whose
/// follow the automatic download limit replaced. A subscription that arrives once its standing has ended counts for
/// nothing (no interest, no permission to use the network) and its states end at once, whatever order the two reach the
/// repository in. The limit as it is when a request would go (`DownloadLimitNow`) decides a replaced follow by itself;
/// a row that went under an unchanged limit is decided only here (`aRowGoneBeforeItsSubscriptionArrivesFetchesNothing`).
///
/// ```swift
/// let standing = SubscriptionStanding()
/// let subscription = await repository.subscribe(request, for: consumer, while: standing)
/// standing.end()   // the view was replaced: a subscription still on its way counts for nothing
/// ```
package final class SubscriptionStanding: Sendable {
    /// Whether the view still wants its subscription.
    private let current = Atomic<Bool>(true)

    /// A standing that holds until `end()`.
    package init() {}

    /// Whether the view still wants its subscription.
    package var isCurrent: Bool {
        current.load(ordering: .acquiring)
    }

    /// The view no longer wants it.
    package func end() {
        current.store(false, ordering: .releasing)
    }
}
