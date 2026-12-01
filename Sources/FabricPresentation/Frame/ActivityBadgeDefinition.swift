package import FabricNotify
package import FabricStore

/// The bell reads just the current account's count, after the shell's first frame.
nonisolated package struct ActivityBadgeDefinition: LiveQueryDefinition {
    package init() {}

    package var interest: Set<InputKind> { [.activityInbox, .membership, .accountData, .redactions] }

    package func touches(_ changes: DirtySet, parameters: ActivityBadgeParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    package func read(_ parameters: ActivityBadgeParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityBadge {
        try ActivityInbox.badge(in: snapshot)
    }

    package func build(_ page: ActivityBadge, parameters: ActivityBadgeParameters, prior: Prior<ActivityBadge>) -> ActivityBadge {
        page
    }
}

nonisolated package struct ActivityBadgeParameters: Sendable, Equatable {
    package init() {}
}
