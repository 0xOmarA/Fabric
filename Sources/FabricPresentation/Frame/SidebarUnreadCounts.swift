package import FabricStore

/// The sidebar and the roomless window both report account totals. Neither
/// should change as another page of conversations comes into view.
nonisolated package struct SidebarUnreadCounts: LiveQueryDefinition {
    package init() {}

    package var interest: Set<InputKind> { [.unreadCounts, .membership] }

    package func touches(_ changes: DirtySet, parameters: NoBindings) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    package func read(_ parameters: NoBindings, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Totals {
        try snapshot.query(Self.counts, parameters).first ?? Totals()
    }

    package struct Totals: SQLRowDecodable, Sendable, Equatable {
        package let threadHighlights: Int
        package let conversations: Int

        fileprivate init() {
            threadHighlights = 0
            conversations = 0
        }

        package init(row: borrowing RowCursor) throws(StoreFailure) {
            threadHighlights = Int(clamping: try row.int64(0))
            conversations = Int(clamping: try row.int64(1))
        }
    }

    /// Main timelines (2) are what All unreads lists. Highlights on
    /// followed threads (4) are shown separately on the Threads link.
    private static let counts: some StoreQuery<NoBindings, Totals> = SyncModule.query(
        """
        SELECT COALESCE(SUM(u.highlight) FILTER (WHERE u.thread = 4), 0),
               COUNT(*) FILTER (WHERE u.thread = 2 AND u.unread > 0)
        FROM room_meta AS m CROSS JOIN room_unread AS u
          ON u.room_nid = m.room_nid AND u.thread IN (2, 4) AND u.root_nid = -1
        WHERE m.own_membership = 1
        """
    )
}
