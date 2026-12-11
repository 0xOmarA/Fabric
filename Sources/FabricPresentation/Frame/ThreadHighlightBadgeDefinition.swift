package import FabricStore

/// Counts unread thread highlights across joined conversations, independent of which list page is showing.
nonisolated package struct ThreadHighlightBadgeDefinition: LiveQueryDefinition {
    package init() {}

    package var interest: Set<InputKind> { [.unreadCounts, .membership] }

    package func touches(_ changes: DirtySet, parameters: ThreadHighlightBadgeParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    package func read(_ parameters: ThreadHighlightBadgeParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int {
        Int(clamping: try snapshot.query(ThreadHighlightBadgeQuery.joined, NoBindings()).first ?? 0)
    }

    package func build(_ page: Int, parameters: ThreadHighlightBadgeParameters, prior: Prior<Int>) -> Int { page }
}

nonisolated package struct ThreadHighlightBadgeParameters: Sendable, Equatable {
    package init() {}
}

/// One lookup per joined room for the followed-threads total. The projection includes every thread with a highlight.
private nonisolated enum ThreadHighlightBadgeQuery: StoreQuery {
    case joined

    typealias Bindings = NoBindings
    typealias Row = Int64

    var module: SchemaModuleID { .sync }

    var sql: StaticString {
        """
        SELECT COALESCE(SUM(u.highlight), 0)
        FROM room_meta AS m CROSS JOIN room_unread AS u
          ON u.room_nid = m.room_nid AND u.thread = 4 AND u.root_nid = -1
        WHERE m.own_membership = 1
        """
    }
}
