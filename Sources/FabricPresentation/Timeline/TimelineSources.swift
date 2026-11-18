package import FabricCore
package import FabricStore
package import FabricSync

/// Where a timeline asks DC for history (DC 7.4): the account's `PaginationController`. Views express demand
/// through the model and never call the network from layout (timeline mode 6); one request per direction is in
/// flight at a time, and an offline request waits at the coordinator's gate, so an offline scroll issues none
/// (C75).
///
/// Demands are owner work. One made while another process owns the account answers `ownershipLost`, and a demand no
/// scroll repeats (a focused event, a jump to date, a thread's first open) waits in the model, shown as waiting, until
/// `untilOwned()` returns, then asks once more (ES 1.3.7 "owner-only demands ... run once as soon as the app owns").
nonisolated package protocol PaginationRequesting: Sendable {
    /// Runs `demand` and reports how it ended; the pages themselves arrive as commits.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult
    /// Returns once this process owns the account, at once when it does, or when the calling task is cancelled.
    func untilOwned() async
    /// The person's Try Again on `gap` after its last request failed: the next demand for it asks the server at once
    /// instead of waiting out the retry policy's delay.
    func retryNow(_ gap: HistoryGap) async
}

extension PaginationRequesting {
    /// A source that is always the owner's (a controller, a stand-in) never waits.
    package func untilOwned() async {}

    /// A source with no retry delays has nothing to forget.
    package func retryNow(_ gap: HistoryGap) async {}
}

/// The account's pagination controller as the source timelines ask for history: an adapter rather than a conformance
/// of `PaginationController`, since an extension of another module's type makes every declaration edit here recompile
/// every file that uses that type.
nonisolated package struct PaginationSource: PaginationRequesting {
    /// The controller asked.
    package let controller: PaginationController

    /// The source over `controller`.
    package init(_ controller: PaginationController) {
        self.controller = controller
    }

    /// Runs `demand` on the controller.
    package func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        await controller.paginate(demand)
    }

    /// Returns once this process owns the account.
    package func untilOwned() async {
        await controller.untilOwned()
    }

    /// Forgets `gap`'s retry instant.
    package func retryNow(_ gap: HistoryGap) async {
        switch gap {
        case .room(let room): await controller.forgetRetryWait(of: room)
        case .thread(let thread): await controller.forgetThreadRetryWait(of: thread)
        }
    }
}

