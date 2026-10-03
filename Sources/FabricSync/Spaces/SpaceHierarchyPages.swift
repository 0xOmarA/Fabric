package import FabricAPI
package import FabricCore

/// The cached `/hierarchy` pages of one space, in page order, as the space browser shows them (DC 9.6
/// "Unjoined intermediates"): the rooms of every page, including subspaces the user has not joined and the
/// rooms below them, which the joined-space graph alone cannot show.
///
/// ```swift
/// let pages = try await hierarchy.open(space, trace: trace)
/// for room in pages.rooms { ... }
/// if case .more = pages.continuation { try await hierarchy.loadMore(space, trace: trace) }
/// ```
package struct SpaceHierarchyPages: Sendable, Equatable {
    /// The space.
    package let space: RoomId
    /// The pages, first page first; never empty once a space has been opened.
    package let pages: [SpaceHierarchyPage]

    /// The rooms of every page in server order.
    package var rooms: [GetSpaceHierarchyResponseRooms] {
        pages.flatMap(\.response.rooms)
    }

    /// Whether the server has rooms beyond the last cached page.
    package var continuation: SpaceHierarchyContinuation {
        pages.last?.continuation ?? .complete
    }
}

/// One cached page.
package struct SpaceHierarchyPage: Sendable, Equatable {
    /// The page's position: 0 for the first page, each later page fetched with the previous page's
    /// `next_batch`.
    package let number: Int64
    /// The decoded page.
    package let response: GetSpaceHierarchyResponse
    /// The commit that stored the page (`fetched_commit`), which decides its staleness.
    package let fetched: CommitSeq

    /// The token of the next page, from `next_batch`.
    package var continuation: SpaceHierarchyContinuation {
        SpaceHierarchyContinuation(nextBatch: response.nextBatch)
    }
}

/// Whether a hierarchy page has a successor.
package enum SpaceHierarchyContinuation: Sendable, Equatable {
    /// The server has more rooms; the next page is fetched with this token as `from`.
    case more(PaginationToken)
    /// The page is the last one.
    case complete

    /// The continuation `next_batch` states; a value that is not a usable token cannot be continued from, so
    /// it reads as the end.
    init(nextBatch: String?) {
        self = nextBatch.flatMap { try? PaginationToken($0) }.map(Self.more) ?? .complete
    }
}

/// The `limit` of every hierarchy request: how many rooms one page holds at most. The spec requires an
/// integer greater than zero, which the constructor enforces.
package struct SpaceHierarchyPageSize: Sendable, Hashable {
    /// The production size: one screenful of a space browser per request.
    package static let standard = SpaceHierarchyPageSize(validated: 50)

    /// The number of rooms.
    package let value: Int64

    /// Validates a positive size.
    package init(_ value: Int64) throws(SpaceHierarchyPageSizeError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Wraps a size known to be positive.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// How old a cached page may be before opening its space refetches it (DC 9.6): a page stored more than
/// `limit` commits before the current commit is stale. Commits, not wall time, measure age, so a store that
/// sat unused does not throw away its cache, and a busy one refreshes it as the account changes.
struct SpaceHierarchyStaleness: Sendable, Equatable {
    /// DC 9.6: older than 10,000 commits.
    static let standard = SpaceHierarchyStaleness(limit: 10_000)

    /// The largest age, in commits, of a page that is still fresh.
    let limit: Int64

    /// Whether a page stored at `fetched` is stale at `current`. A page from a commit after `current` (read in
    /// an older snapshot than the one that stored it) is fresh.
    func isStale(fetched: CommitSeq, current: CommitSeq) -> Bool {
        let age = current.value.subtractingReportingOverflow(fetched.value)
        return !age.overflow && age.partialValue > limit
    }
}

/// Why a hierarchy page size was refused.
package enum SpaceHierarchyPageSizeError: Error, Sendable, Equatable {
    /// The size was zero or negative.
    case notPositive(Int64)
}
