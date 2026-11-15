package import FabricCore

/// When the retry timer of the on-demand fetch asks the backup again for a session it held no key for (EI 1.27
/// "On-demand fetch"): the rules as a value, so they are tested without a store, a server or a clock.
///
/// A fetch that found no key is not final: the device that sent the message may back its key up seconds later. The pace
/// for one session within one lease of the account:
///
/// - a session first seen waiting while the lease runs was just asked by its message's decryption (`ensureOnce`); it is
///   asked again `steps[0]` (1 minute) later, then `steps[1]` (5 minutes) and `steps[2]` (30 minutes) after each ask, and
///   then not again in this lease;
/// - a session already waiting when the lease starts (a launch, or the agent taking the account over) is asked once at
///   the start, then follows the same steps;
/// - when a version read shows the backup's keys changed (`BackupKeysMark.changed(to:)`), every waiting session is due
///   at once, whatever its step; its steps go on from where they were.
///
/// However many sessions are due, at most `asksPerMinute` (20) are asked in any `window` (60 s) across the account; the
/// rest wait for the window, most urgent message first (focused room, then summary, notification candidate,
/// background). A session that stops waiting (its message decrypted, or the backup's copy was refused and its message
/// shows that reason) leaves the pace.
///
/// ```swift
/// pace.observe(waiting, mark: mark, at: clock.now)
/// let asks = pace.take(at: clock.now)
/// let wake = pace.nextLook(at: clock.now)
/// ```
package struct BackupFetchPace: Sendable {
    /// The waits between one session's asks, in order; after the last, the session waits for the next lease or a change
    /// of the backup.
    package static let steps: [Duration] = [.seconds(60), .seconds(5 * 60), .seconds(30 * 60)]
    /// The most sessions asked again in any `window`, across the account.
    package static let asksPerMinute = 20
    /// The window `asksPerMinute` counts in.
    package static let window = Duration.seconds(60)

    /// Each waiting session's place in the pace.
    private var entries: [MegolmSessionId: Entry] = [:]
    /// The instants of the asks within the last `window`, oldest first.
    private var recent: [ClockReading] = []
    /// The backup's mark as last seen, if any.
    private var mark: BackupKeysMark?
    /// Whether the first observation of the lease was made.
    private var started = false

    /// A pace with nothing waiting, before the lease's first observation.
    package init() {}

    /// Takes in the sessions waiting now and the backup's mark, read together at `now`.
    package mutating func observe(_ waiting: [WaitingFetch], mark: BackupKeysMark?, at now: ClockReading) {
        let firstOfLease = !started
        started = true
        var kept: [MegolmSessionId: Entry] = [:]
        for session in waiting {
            if var entry = entries[session.session] {
                entry.fetch = session
                kept[session.session] = entry
            } else if firstOfLease {
                kept[session.session] = Entry(fetch: session, next: now, asks: 0)
            } else {
                kept[session.session] = Entry(fetch: session, next: now.advanced(by: Self.steps[0]), asks: 1)
            }
        }
        entries = kept
        if let seen = self.mark, let mark, seen.changed(to: mark) {
            for session in entries.keys {
                entries[session]?.next = now
            }
        }
        if let mark {
            self.mark = mark
        }
    }

    /// The sessions to ask now, most urgent first, as many as the window allows; each is recorded as asked at `now` and
    /// moves to its next step.
    package mutating func take(at now: ClockReading) -> [WaitingFetch] {
        forget(before: now)
        let room = Self.asksPerMinute - recent.count
        guard room > 0 else {
            return []
        }
        let chosen = due(at: now).prefix(room)
        for session in chosen {
            guard var entry = entries[session.session] else {
                continue
            }
            entry.asks += 1
            entry.next = entry.asks <= Self.steps.count ? now.advanced(by: Self.steps[entry.asks - 1]) : nil
            entries[session.session] = entry
            recent.append(now)
        }
        return Array(chosen)
    }

    /// When to look again with no commit in between: the earliest next ask, or, while asks are due but the window is
    /// full, when its oldest ask leaves it; absent when nothing waits for a time.
    package func nextLook(at now: ClockReading) -> ClockReading? {
        let earliest = entries.values.compactMap(\.next).min()
        guard let earliest else {
            return nil
        }
        let inWindow = recent.filter { $0.advanced(by: Self.window) > now }
        if earliest <= now, inWindow.count >= Self.asksPerMinute, let oldest = inWindow.first {
            return oldest.advanced(by: Self.window)
        }
        return earliest
    }

    /// The sessions whose next ask is due at `now`, most urgent first, then the longest due, then by session.
    private func due(at now: ClockReading) -> [WaitingFetch] {
        entries.values.filter { $0.next.map { $0 <= now } ?? false }
            .sorted { lhs, rhs in
                (lhs.fetch.priority, lhs.next ?? now, lhs.fetch.session.rawValue) < (rhs.fetch.priority, rhs.next ?? now, rhs.fetch.session.rawValue)
            }
            .map(\.fetch)
    }

    /// Drops the asks that left the window by `now`.
    private mutating func forget(before now: ClockReading) {
        recent.removeAll { $0.advanced(by: Self.window) <= now }
    }

    /// One waiting session's place in the pace.
    private struct Entry: Sendable {
        /// The session as last read.
        var fetch: WaitingFetch
        /// When it is asked next; absent once its steps are done in this lease.
        var next: ClockReading?
        /// How many times it was asked in this lease, counting its decryption's ask for a session first seen in it.
        var asks: Int
    }
}

/// A session that a fetch found missing from the current backup version and that a message still waits for.
package struct WaitingFetch: Sendable, Equatable {
    /// The session.
    package let session: MegolmSessionId
    /// The room the fetch asks under.
    package let room: RoomId
    /// The most urgent re-decryption priority of its waiting messages (1 focused, 2 summary, 3 notification candidate,
    /// 4 background).
    package let priority: Int64

    /// A waiting session from its parts.
    package init(session: MegolmSessionId, room: RoomId, priority: Int64) {
        self.session = session
        self.room = room
        self.priority = priority
    }
}
