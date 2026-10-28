package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import Synchronization

/// Typing and presence: latest-value maps in memory, never written to the store (DC 6.4 "Ephemeral"; backbone 6.6).
///
/// The engine replaces a room's typing set whenever a response carries `m.typing` for it and records the latest
/// presence per user; presentation reads snapshots and wakes on the change stream, which buffers only the newest
/// wakeup, so a burst of responses produces one refresh (Law 21). The agent's filter excludes both (backbone 2.6).
///
/// ```swift
/// let typing = state.snapshot().typing[room] ?? []
/// for await _ in state.changes() { ... }
/// ```
package final class EphemeralState: Sendable {
    /// The maps.
    private let maps = Mutex(EphemeralMaps())
    /// The change wakeups, a tracked stream (backbone 3.7): a reader parked on them is idle for a manual clock.
    private let wakeups: TrackedStreamPair<Void>

    /// Empty maps.
    package init() {
        wakeups = TrackedStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// The current maps.
    package func snapshot() -> EphemeralMaps {
        maps.withLock { $0 }
    }

    /// One wakeup per batch of changes, newest only.
    package func changes() -> TrackedStream<Void> {
        wakeups.stream
    }

    /// Records one response's typing reports and presence events.
    func record(typing: [RoomId: [UserId]], presence: [Decoded<PresenceEvent>]) {
        guard !typing.isEmpty || !presence.isEmpty else {
            return
        }
        maps.withLock { maps in
            maps.typing.merge(typing) { _, new in new }
            for case .valid(let event, _) in presence {
                maps.presence[event.sender] = PresenceReport(content: event.content)
            }
        }
        wakeups.continuation.yield(())
    }
}

/// The latest ephemeral values.
package struct EphemeralMaps: Sendable, Equatable {
    /// The users typing per room.
    package var typing: [RoomId: [UserId]] = [:]
    /// The latest presence per user.
    package var presence: [UserId: PresenceReport] = [:]

    /// Empty maps.
    package init() {}
}

/// One user's latest presence, as sent.
package struct PresenceReport: Sendable, Equatable {
    /// `presence`, when it is a string.
    package let state: String?
    /// `currently_active`, when it is a boolean.
    package let currentlyActive: Bool?

    /// The report of one `m.presence` content.
    init(content: EventContentView) {
        state = try? content.view.decode(String.self, at: "presence")
        currentlyActive = try? content.view.decode(Bool.self, at: "currently_active")
    }
}
