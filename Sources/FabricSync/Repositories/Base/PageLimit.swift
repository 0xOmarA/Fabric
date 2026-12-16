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
