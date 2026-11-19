package import FabricCore

/// `search_doc.doc_id`, equal to the FTS5 rowid: the event's clamped `origin_server_ts` in milliseconds shifted
/// left 16 bits, plus a tie counter (DC 14.3 "Document key").
///
/// Rowid order is therefore message-time order whatever order pages were fetched or indexed in (attack
/// R2-PERFORMANCE-04): back-filled 2016 pages get small keys, last week's live messages large ones. The
/// timestamp is clamped to `[0, receive time]` and to 46 bits, so a forged future timestamp sorts at its
/// arrival and every key fits a positive `Int64`. This is the only use of `origin_server_ts` in search (Law 14).
package struct SearchDocKey: Sendable, Hashable, Comparable {
    /// The stored rowid.
    package let rawValue: Int64

    /// The largest clamped timestamp: 2^46 - 1 ms (year 4199).
    package static let timestampLimit: Int64 = (1 << 46) - 1
    /// The largest tie counter: 65,535 events per millisecond per account.
    package static let tieLimit: Int64 = 0xFFFF

    /// Wraps a stored rowid; FTS5 and `search_doc` hold only keys this type wrote.
    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    /// The key of tie `tie` in millisecond `milliseconds` (already clamped).
    package init(milliseconds: ClampedTimestamp, tie: Int64) {
        rawValue = (milliseconds.value << 16) | (tie & Self.tieLimit)
    }

    /// The clamped millisecond this key belongs to.
    package var milliseconds: Int64 { rawValue >> 16 }

    /// Orders by rowid, which is message-time order.
    package static func < (lhs: SearchDocKey, rhs: SearchDocKey) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The first key of `milliseconds`.
    package static func first(of milliseconds: ClampedTimestamp) -> SearchDocKey {
        SearchDocKey(milliseconds: milliseconds, tie: 0)
    }

    /// The last key of `milliseconds`.
    package static func last(of milliseconds: ClampedTimestamp) -> SearchDocKey {
        SearchDocKey(milliseconds: milliseconds, tie: tieLimit)
    }
}

/// An `origin_server_ts` clamped to `[0, receive limit]` and to 46 bits (DC 14.3).
package struct ClampedTimestamp: Sendable, Hashable, Comparable {
    /// Milliseconds since the epoch, in `0...SearchDocKey.timestampLimit`.
    package let value: Int64

    /// Clamps `originServerTimestamp` to `[0, limit]` and to the key's 46 bits.
    package init(_ originServerTimestamp: Int64, receivedBy limit: ServerInstant) {
        let upper = min(max(0, limit.milliseconds), SearchDocKey.timestampLimit)
        value = min(max(0, originServerTimestamp), upper)
    }

    /// The millisecond before this one, or nil at zero (the search for a free tie walks backwards).
    package var previous: ClampedTimestamp? {
        value > 0 ? ClampedTimestamp(exact: value - 1) : nil
    }

    /// Orders by milliseconds.
    package static func < (lhs: ClampedTimestamp, rhs: ClampedTimestamp) -> Bool { lhs.value < rhs.value }

    /// A value already inside the range.
    private init(exact value: Int64) {
        self.value = value
    }
}

/// The homeserver-clock instant that bounds document timestamps: a forged future `origin_server_ts` is clamped
/// to it, so it cannot sort above messages that arrived later (DC 14.3).
///
/// The account runtime implements it from the newest HTTP `Date` header it has seen (backbone 3.7), the same
/// clock persisted deadlines use; tests pass a fixed instant. Reading it never blocks: projections call it
/// inside the writer's transaction.
package protocol SearchReceiveClock: Sendable {
    /// The latest instant a response was received at, on the homeserver's clock.
    func receiveLimit() -> ServerInstant
}

/// A receive clock that always answers the same instant (tests, benchmarks, fixtures).
package struct FixedSearchReceiveClock: SearchReceiveClock {
    /// The instant.
    private let instant: ServerInstant

    /// A clock stopped at `instant`.
    package init(_ instant: ServerInstant) {
        self.instant = instant
    }

    /// The fixed instant.
    package func receiveLimit() -> ServerInstant {
        instant
    }
}
