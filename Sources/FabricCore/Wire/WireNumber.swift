/// The ranges every number a server or another person sends is brought into where it is decoded, so that no
/// arithmetic on it afterwards can trap and nothing shows an absurd figure.
///
/// A hostile or broken homeserver can put any integer JSON allows into a count, a timestamp or a duration
/// (`"highlight_count": 9223372036854775807`); one such count summed with an invite once stopped the app at every
/// launch (the Dock badge). The rule: a count is never negative and never above `countCeiling`; a duration is never
/// negative and never above `durationCeiling`; a timestamp outside `timestampWindow` is unknown (or, where the event
/// must carry one, pinned to the window's edge); any other integer stays within canonical JSON's range
/// (`integerLimit`, the spec's own bound). Sums of a few thousand values in these ranges cannot leave `Int64`.
/// Lint L48 keeps an integer decoded from the wire from bypassing this.
///
/// ```swift
/// highlights = WireNumber.count(try json.decode(Int64.self, at: "highlight_count"))
/// sent = WireNumber.pinnedInstant(try json.decode(Int64.self, at: "origin_server_ts"))
/// ```
package enum WireNumber {
    /// The largest magnitude of a canonical JSON integer, 2^53 - 1 (spec "Canonical JSON").
    package static let integerLimit: Int64 = (1 << 53) - 1
    /// The largest count taken from the wire: a billion members, unread messages or replies.
    package static let countCeiling: Int64 = 1_000_000_000
    /// The longest duration taken from the wire, in milliseconds: one hundred years.
    package static let durationCeiling: Int64 = 3_155_760_000_000
    /// The timestamps the app uses, in milliseconds since the Unix epoch: 1970-01-01 to 9999-12-31 UTC, the years a
    /// calendar and a date formatter handle.
    package static let timestampWindow: ClosedRange<Int64> = 0...253_402_300_799_999

    /// `raw` within canonical JSON's integer range.
    package static func integer(_ raw: Int64) -> Int64 {
        min(max(raw, -integerLimit), integerLimit)
    }

    /// `raw` as a count: zero when negative, `countCeiling` when above it.
    package static func count(_ raw: Int64) -> Int64 {
        min(max(raw, 0), countCeiling)
    }

    /// `raw` milliseconds as a duration: zero when negative, `durationCeiling` when above it.
    package static func milliseconds(_ raw: Int64) -> Int64 {
        min(max(raw, 0), durationCeiling)
    }

    /// The instant `raw` milliseconds after the epoch, or `nil` (unknown) outside `timestampWindow`.
    package static func instant(_ raw: Int64) -> ServerInstant? {
        timestampWindow.contains(raw) ? ServerInstant(milliseconds: raw) : nil
    }

    /// The instant `raw` milliseconds after the epoch, pinned to the nearer end of `timestampWindow` outside it: for a
    /// field every event must carry (`origin_server_ts`), whose value is evidence only and never an ordering key.
    package static func pinnedInstant(_ raw: Int64) -> ServerInstant {
        ServerInstant(milliseconds: min(max(raw, timestampWindow.lowerBound), timestampWindow.upperBound))
    }
}
