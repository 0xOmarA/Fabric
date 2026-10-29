internal import FabricCore

/// The deadlines of a fixed-rate tick loop (the quality sampler, the synthetic capture; ES 1.6.6): the points
/// `due + k × interval` of the grid through the tick just made, and never a tick already missed.
///
/// A loop that only adds the interval to its last deadline catches up on every tick it missed, back to back: after a
/// main-actor stall, and on the system's continuous clock after a machine sleep, which that clock counts while
/// `OpenedClock.sleep(until:)` returns at once for a deadline that has passed. A window left open across an hour of
/// sleep would then ask WebRTC for 1,800 statistics reports on wake, and the synthetic capture would draw every
/// missed frame on the main actor. Like the DispatchSource timers the loops replaced, which merged missed firings into
/// one, the next deadline after a late tick is the first point of the grid after the clock's reading; a tick that is
/// on time keeps the plain next point, so a manual clock that misses no tick counts every one.
struct TickGrid: Sendable {
    /// The time between two ticks; a grid needs it positive, and a non-positive one degrades to "tick again now".
    let interval: Duration

    /// The deadline of the tick after the one due at `due`, read at `now`: `due + interval` while it is still ahead,
    /// otherwise the first point of the grid strictly after `now`, so one late tick is followed by none it missed.
    func deadline(after due: ClockReading, now: ClockReading) -> ClockReading {
        let next = due.advanced(by: interval)
        let step = interval.attoseconds
        guard next <= now, step > 0 else {
            return next
        }
        // `step` is positive, so the remainder neither overflows nor traps, and `step - behind` lies in `1...step`.
        let behind = due.duration(to: now).attoseconds.remainderReportingOverflow(dividingBy: step).partialValue
        return now.advanced(by: Duration(attoseconds: step - behind))
    }
}
