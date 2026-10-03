/// An immutable page of repository rows with the position the next page starts after (backbone 6.5).
///
/// Repositories hand presentation value pages, never references to mutable models. A page query asks for one
/// row more than its limit, so the page knows whether more rows follow without a second query.
///
/// ```swift
/// let rows = try snapshot.query(RoomListFirstPageQuery.page, limit.probe)
/// let page = ValuePage(fetched: rows, limit: limit) { RoomListCursor(sortKey: $0.sortKey) }
/// ```
package struct ValuePage<Item: Sendable, Cursor: Sendable & Hashable>: Sendable {
    /// The rows, in the repository's order, at most the limit.
    package let items: [Item]
    /// Whether more rows follow, and where.
    package let continuation: PageContinuation<Cursor>

    /// A page from rows fetched with `limit.probe`: a row beyond the limit proves that more follow.
    package init(fetched rows: [Item], limit: PageLimit, cursor: (Item) -> Cursor) {
        items = Array(rows.prefix(limit.value))
        continuation =
            switch (rows.count > limit.value, items.last) {
            case (true, .some(let last)): .more(after: cursor(last))
            case (true, .none), (false, _): .end
            }
    }
}

/// Whether a page is the last one.
package enum PageContinuation<Cursor: Sendable & Hashable>: Sendable, Hashable {
    /// More rows follow the given position.
    case more(after: Cursor)
    /// This page holds the last rows.
    case end
}

/// The number of rows a page may hold: 1 to 500.
///
/// The bound keeps any one read transaction short on the app's reader connections (the timeline's 400-row
/// window and the room list's 60-row first page fit; backbone 9.1).
package struct PageLimit: Sendable, Hashable {
    /// The largest page.
    package static let maximum = 500

    /// The number of rows.
    package let value: Int

    /// Validates a limit.
    package init(_ value: Int) throws(PageLimitError) {
        guard (1...Self.maximum).contains(value) else {
            throw .outOfRange(value)
        }
        self.value = value
    }

    /// The `LIMIT` a page query binds: one row more than the page, to learn whether more rows follow.
    package var probe: Int64 { Int64(value) + 1 }
}

/// Why a page limit was refused.
package enum PageLimitError: Error, Sendable, Equatable {
    /// A page holds 1 to `PageLimit.maximum` rows.
    case outOfRange(Int)
}
