package import FabricCore

/// Whether the app is the frontmost application, the only fact that decides if a ring is mirrored in the app.
nonisolated package enum AppActivity: Sendable, Equatable {
    /// The app is active: the user is looking at it.
    case active
    /// Another application is in front, or the app is hidden.
    case inactive
}

/// Which call surfaces are on screen, decided from every session's facts as a pure function (ES 1.6.7).
///
/// A call window exists for each call that holds the device's attention and for each ended call whose window
/// the user has not closed yet (so the end reason can be read). A ringing call is mirrored silently: inside the
/// call window as a call waiting entry while a call is in progress, otherwise in its own panel, and in neither
/// when the app is not frontmost, where the system notification is the whole presentation (PN 1.9). Keeping the
/// decision here means the coordinator only applies a plan, and the rules are checked without any window.
///
/// ```swift
/// let plan = CallSurfacePlan(sessions: facts, retained: kept, hidden: closed, app: .active)
/// ```
nonisolated package struct CallSurfacePlan: Sendable, Equatable {
    /// The rooms whose call window is shown, in room order.
    package let windows: [RoomId]
    /// The rooms whose ring is mirrored in a panel of its own, in room order.
    package let rings: [RoomId]
    /// The rooms whose ring is mirrored as a call waiting entry of the open call window, in room order.
    package let waiting: [RoomId]

    /// The plan for `sessions`; `retained` are the rooms of ended calls whose window is still open and `hidden`
    /// the rooms whose window the user closed while the call goes on, which stay out of the plan until reopened.
    package init(sessions: [CallFacts], retained: Set<RoomId>, hidden: Set<RoomId>, app: AppActivity) {
        let inCall = sessions.filter(\.isInCall).map(\.room).filter { !hidden.contains($0) }
        let ended = sessions.filter { facts in
            if case .ended = facts.stage { retained.contains(facts.room) } else { false }
        }.map(\.room)
        windows = Self.ordered(inCall + ended)
        let ringing = Self.ordered(sessions.filter(\.isRinging).map(\.room))
        switch (inCall.isEmpty, app) {
        case (false, _):
            waiting = ringing
            rings = []
        case (true, .active):
            waiting = []
            rings = ringing
        case (true, .inactive):
            waiting = []
            rings = []
        }
    }

    /// Room IDs without duplicates in a stable order.
    private static func ordered(_ rooms: [RoomId]) -> [RoomId] {
        Array(Set(rooms)).sorted { $0.rawValue < $1.rawValue }
    }
}
