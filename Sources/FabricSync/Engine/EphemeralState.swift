package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import Synchronization

/// Typing and presence: latest-value maps in memory, never written to the store (DC 6.4 "Ephemeral"; backbone 6.6).
///
/// The engine replaces a room's whole typing list whenever a response carries `m.typing` for it (the spec's REPLACE
/// rule: a user missing from the list is no longer typing; a response without `m.typing` for a room changes nothing)
/// and records the latest presence per user. An on-demand `GET /presence/{userId}/status` answer merges in only when
/// it was asked after the map's entry arrived (`merge(fetched:for:)`), so a slower fetch never hides a newer sync
/// report.
///
/// One value lives for a whole lease (FabricRuntime holds it in the owner parts and hands it to every supervised sync
/// run, so a watchdog restart keeps the maps). Readers take snapshots and wake on `changes()`, which gives each caller
/// a stream of its own (several rooms and the sidebar observe at once), buffering only the newest wakeup, so a burst of
/// responses produces one refresh per observer (Law 21). `revision` counts the changes, so a reader can tell a change
/// it has not seen from one it has. The agent's filter excludes both (backbone 2.6).
///
/// ```swift
/// let typing = state.snapshot().typing[room] ?? []
/// for await _ in state.changes() { ... }
/// ```
package final class EphemeralState: EphemeralReading {
    /// The maps.
    private let maps = Mutex(EphemeralMaps())
    /// The observers' wakeups.
    private let wakes: EphemeralWakes

    /// Empty maps whose changes wake `wakes`' observers: a lease's state wakes the process's relay for the account, so
    /// observers outlive the lease (FabricRuntime's `AccountEphemeral`).
    package init(wakes: EphemeralWakes) {
        self.wakes = wakes
    }

    /// Empty maps with observers of their own.
    package convenience init() {
        self.init(wakes: EphemeralWakes())
    }

    /// The current maps.
    package func snapshot() -> EphemeralMaps {
        maps.withLock { $0 }
    }

    /// A stream of its own for the caller: one wakeup per batch of changes, newest only; it ends when the caller stops
    /// iterating it.
    package func changes() -> TrackedStream<Void> {
        wakes.subscribe()
    }

    /// Records one response's typing reports and presence events, received at `receivedAt`: each room the response
    /// names gets the response's list whole, and each valid presence event replaces its sender's report.
    func record(typing: [RoomId: [UserId]], presence: [Decoded<PresenceEvent>], receivedAt: ContinuousClock.Instant) {
        guard !typing.isEmpty || !presence.isEmpty else {
            return
        }
        maps.withLock { maps in
            maps.typing.merge(typing) { _, new in new }
            for case .valid(let event, _) in presence {
                maps.presence[event.sender] = PresenceReport(content: event.content, receivedAt: receivedAt)
            }
            maps.revision &+= 1
        }
        wakes.publish()
    }

    /// Merges the answer of an on-demand presence read of `user` (asked at `report.received`): it replaces the entry only
    /// when there is none or the entry arrived before the read was asked, keeping the entry's name and avatar, which
    /// the read does not carry.
    package func merge(fetched report: PresenceReport, for user: UserId) -> PresenceMerge {
        let merged = maps.withLock { maps -> PresenceMerge in
            let current = maps.presence[user]
            if let current, current.received >= report.received {
                return .olderThanKnown
            }
            maps.presence[user] = report.keeping(identityOf: current)
            maps.revision &+= 1
            return .merged
        }
        if case .merged = merged {
            wakes.publish()
        }
        return merged
    }

    /// Empties the maps (the lease ended: nothing of it may stay visible) and wakes the observers.
    package func clear() {
        maps.withLock { maps in
            maps.typing = [:]
            maps.presence = [:]
            maps.revision &+= 1
        }
        wakes.publish()
    }
}

/// What reads typing and presence: a lease's `EphemeralState`, or FabricRuntime's per-account relay over whichever
/// lease runs.
package protocol EphemeralReading: Sendable {
    /// The current maps.
    func snapshot() -> EphemeralMaps
    /// A stream of the caller's own, woken after each batch of changes; a tracked stream, so an observer parked on it is
    /// idle to a manual clock (backbone 3.7).
    func changes() -> TrackedStream<Void>
}

/// Whether an on-demand presence answer was taken.
package enum PresenceMerge: Sendable, Equatable {
    /// It replaced the user's entry.
    case merged
    /// The entry arrived after the read was asked; it stays.
    case olderThanKnown
}

/// The fan-out of ephemeral wakeups: each subscriber gets its own stream, buffering the newest wakeup only, and a
/// stream its subscriber dropped leaves the set.
package final class EphemeralWakes: Sendable {
    /// The live subscribers.
    private let observers = Mutex(WakeObservers())

    /// No subscribers.
    package init() {}

    /// A new subscriber's stream: a `TrackedStream`, so a subscriber parked with no wakeup is idle to a manual clock and
    /// `publish` counts it busy again before waking it (backbone 3.7, lint L23).
    package func subscribe() -> TrackedStream<Void> {
        let made = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = observers.withLock { $0.add(made.continuation) }
        made.continuation.onTermination = { [weak self] _ in
            self?.remove(id)
        }
        return made.stream
    }

    /// Wakes every subscriber.
    package func publish() {
        for continuation in observers.withLock({ Array($0.continuations.values) }) {
            continuation.yield(())
        }
    }

    /// The number of live subscribers (tests count them exactly).
    package var subscriberCount: Int {
        observers.withLock { $0.continuations.count }
    }

    /// Removes a subscriber whose stream ended.
    private func remove(_ id: UInt64) {
        _ = observers.withLock { $0.continuations.removeValue(forKey: id) }
    }
}

/// The subscribers of an `EphemeralWakes`.
private struct WakeObservers: Sendable {
    /// The continuations by subscription number.
    var continuations: [UInt64: TrackedStream<Void>.Continuation] = [:]
    /// The last subscription number handed out.
    var last: UInt64 = 0

    /// Adds `continuation` under a new number and returns it.
    mutating func add(_ continuation: TrackedStream<Void>.Continuation) -> UInt64 {
        last &+= 1
        continuations[last] = continuation
        return last
    }
}

/// The latest ephemeral values.
package struct EphemeralMaps: Sendable, Equatable {
    /// The users typing per room, in the server's order.
    package var typing: [RoomId: [UserId]] = [:]
    /// The latest presence per user.
    package var presence: [UserId: PresenceReport] = [:]
    /// How many changes the maps have seen.
    package var revision: UInt64 = 0

    /// Empty maps.
    package init() {}
}

/// One user's latest presence, as sent (`m.presence` or `GET /presence/{userId}/status`), with when it arrived.
package struct PresenceReport: Sendable, Equatable {
    /// `presence`, when it is a string.
    package let state: String?
    /// `currently_active`, when it is a boolean.
    package let currentlyActive: Bool?
    /// When the user was last active: the arrival instant minus `last_active_ago`, so "last active N ago" can be
    /// worked out at any later time.
    package let lastActive: LastActivity
    /// `status_msg`, when it is a non-empty string (an empty one means no message).
    package let statusMessage: String?
    /// `displayname`, when it is a string.
    package let displayName: String?
    /// `avatar_url`, when it is an `mxc://` URI.
    package let avatarURL: MxcUri?
    /// When the report arrived (for a read, when it was asked).
    package let received: ContinuousClock.Instant

    /// A report from its parts.
    package init(
        state: String?, currentlyActive: Bool?, lastActive: LastActivity, statusMessage: String?, displayName: String?, avatarURL: MxcUri?,
        received: ContinuousClock.Instant
    ) {
        self.state = state
        self.currentlyActive = currentlyActive
        self.lastActive = lastActive
        self.statusMessage = statusMessage
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.received = received
    }

    /// The report of one `m.presence` content received at `receivedAt`; a field of the wrong JSON type is absent.
    init(content: EventContentView, receivedAt: ContinuousClock.Instant) {
        state = try? content.view.decode(String.self, at: "presence")
        currentlyActive = try? content.view.decode(Bool.self, at: "currently_active")
        lastActive = LastActivity(ago: (try? content.view.decode(Int64.self, at: "last_active_ago")).map(WireNumber.milliseconds), receivedAt: receivedAt)
        statusMessage = Self.message(try? content.view.decode(String.self, at: "status_msg"))
        displayName = try? content.view.decode(String.self, at: "displayname")
        avatarURL = try? content.view.decode(MxcUri.self, at: "avatar_url")
        received = receivedAt
    }

    /// A status message, or none for an absent or empty one.
    package static func message(_ text: String?) -> String? {
        guard let text, !text.isEmpty else {
            return nil
        }
        return text
    }

    /// This report with `earlier`'s name and avatar where it carries none.
    func keeping(identityOf earlier: PresenceReport?) -> PresenceReport {
        PresenceReport(
            state: state, currentlyActive: currentlyActive, lastActive: lastActive, statusMessage: statusMessage,
            displayName: displayName ?? earlier?.displayName, avatarURL: avatarURL ?? earlier?.avatarURL, received: received)
    }
}

/// When a user was last active.
package enum LastActivity: Sendable, Equatable {
    /// At this instant of the continuous clock.
    case at(ContinuousClock.Instant)
    /// The report carried no `last_active_ago`.
    case notReported

    /// The instant `ago` milliseconds before `receivedAt`; a negative or absent value is not reported.
    package init(ago milliseconds: Int64?, receivedAt: ContinuousClock.Instant) {
        guard let milliseconds, milliseconds >= 0 else {
            self = .notReported
            return
        }
        self = .at(receivedAt.advanced(by: .milliseconds(-milliseconds)))
    }
}
