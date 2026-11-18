package import FabricCore

/// When a key request that went unanswered is asked again (EI 1.22, the audit's B-4): the rules as values, so they are
/// tested without a store, a server or a clock.
///
/// A request this Mac sent to its other devices may go unanswered because none of them held the key then; one may get it
/// later from its own restore, a forward or a late share. A request that could not be sent (offline until its retries
/// ran out) ends `cancelled`. Either way nothing new arrives for old history to ask again. So each session still
/// unreadable for a reason another device's answer can cure is asked again `steps[0]` (1 hour) after its request was
/// seen settled, then `steps[1]` (6 hours) and `steps[2]` (24 hours) after each new ask, and then never by this pace.
/// The count and the time of the last ask are stored with the request (`key_request.asks`, `asked_at`, homeserver
/// time), so quitting and reopening the app neither repeats an ask nor restarts the steps.
///
/// Messages sent before this device existed (`sentBeforeThisDevice`) are not on this pace: they are asked once when they
/// are first seen and again when this Mac or another own device becomes verified (`KeyReRequests`), and the backup is
/// asked for them by its own restore. At most `perTick` sessions are asked in one tick, ticks at least `tickSpacing`
/// apart, most urgent message first; with nothing due and nothing waiting to be stamped, no timer exists.
///
/// ```swift
/// let due = KeyRequestPace.due(asks: row.asks, askedAt: stamped)   // nil after the 24-hour ask
/// ```
package enum KeyRequestPace {
    /// The waits before each ask again, in order; after the last, a session is not asked again by this pace.
    package static let steps: [Duration] = [.seconds(3_600), .seconds(6 * 3_600), .seconds(24 * 3_600)]
    /// The most sessions asked again in one tick.
    package static let perTick = 20
    /// The least time between two ticks that ask.
    package static let tickSpacing = Duration.seconds(60)

    /// When a request that was asked again `asks` times, the last time (or first seen settled) at `askedAt`, is due
    /// again; nil once every step was taken.
    package static func due(asks: Int64, askedAt: ServerInstant) -> ServerInstant? {
        guard asks >= 0, asks < Int64(steps.count) else {
            return nil
        }
        return askedAt.advanced(by: steps[Int(asks)])
    }
}
