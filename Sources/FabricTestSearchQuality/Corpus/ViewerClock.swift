internal import Foundation

/// The viewer's time zone and its local days (spec Q12: dates are read in this Mac's time zone, from local midnight to
/// midnight). An engine under test reads dates with `corpus.clock`, never in UTC.
package struct ViewerClock: Sendable, Hashable {
    /// The zone's IANA name, such as "Europe/Berlin".
    package let timeZone: String

    /// The clock of `timeZone`; an unknown name reads as UTC.
    package init(timeZone: String) {
        self.timeZone = timeZone
    }

    /// The local day holding `time` (milliseconds since 1970, UTC).
    package func day(containing time: Int64) -> CivilDay {
        CivilDay(containing: time + offset(at: time))
    }

    /// The first millisecond of local day `day`.
    package func start(of day: CivilDay) -> Int64 {
        time(of: day, minute: 0)
    }

    /// The instant whose local wall clock reads `minute` minutes after midnight of `day` (a wall time the clock skips
    /// in spring reads as the instant after the skip).
    package func time(of day: CivilDay, minute: Int) -> Int64 {
        let wall = day.start + Int64(minute) * 60_000
        let first = wall - offset(at: wall)
        return wall - offset(at: first)
    }

    /// The zone's offset from UTC at `time`, in milliseconds.
    private func offset(at time: Int64) -> Int64 {
        let zone = TimeZone(identifier: timeZone) ?? TimeZone(secondsFromGMT: 0) ?? TimeZone.current
        return Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(time) / 1_000))) * 1_000
    }
}
