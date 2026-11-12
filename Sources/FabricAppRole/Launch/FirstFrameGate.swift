package import FabricCore
package import FabricPresentation

/// Ends `launch.firstFrame` (ES 1.9 step 4, backbone 7.5): the first display refresh at which the window shows what the
/// launch read from the store, with the room list populated (or the account's empty or unreadable state, or the
/// sign-in form when no account exists).
///
/// It asks for a frame and, at each one, checks the window; while the room list is still loading it asks again, so it
/// runs again in a later pass of the same refresh (after the list applied its rows) or at the next one. It fires once.
/// Nothing that touches the network, decrypts, prompts for the Keychain or creates a WebRTC factory runs before it
/// fires: the runtime starts only when it has (C83).
///
/// A window that is hidden, minimized, covered or on another Space gets no display refresh at all, so the launch never
/// waits for one without a bound: `fireWithoutFrame()` fires the gate when the launch's deadline passed or the app is
/// quitting during its launch. Neither the engine's start nor a quit depends on the window being visible.
///
/// ```swift
/// let gate = FirstFrameGate(scheduler: scheduler, readiness: { session.firstFrameReadiness }) { rooms in startRuntime() }
/// gate.arm()
/// ```
package final class FirstFrameGate: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// What the window shows now.
    private let readiness: () -> FirstFrameReadiness
    /// Called once, at the first frame that shows the window's launch content.
    private let fired: (Int) -> Void
    /// Whether it fired.
    private var state = GateState.waiting
    /// The interval of `launch.firstFrame`, begun when the process started.
    private let interval: ActiveSignpost

    /// A gate reading `readiness` at `scheduler`'s frames, ending `interval` and calling `fired` with the number of
    /// rooms shown.
    package init(
        scheduler: any FrameScheduling, interval: ActiveSignpost, readiness: @escaping () -> FirstFrameReadiness, fired: @escaping (Int) -> Void
    ) {
        self.scheduler = scheduler
        self.interval = interval
        self.readiness = readiness
        self.fired = fired
    }

    /// Whether it fired.
    package var hasFired: Bool {
        if case .fired = state { true } else { false }
    }

    /// Asks for the first frame.
    package func arm() {
        guard case .waiting = state else {
            return
        }
        scheduler.requestFrame(for: self)
    }

    /// Fires now, without a display refresh, with the rooms the window shows at this moment (zero while its list is
    /// still loading); does nothing once the gate fired.
    package func fireWithoutFrame() {
        guard case .waiting = state else {
            return
        }
        state = .fired
        interval.end()
        switch readiness() {
        case .waiting: fired(0)
        case .shown(let rooms): fired(rooms)
        }
    }

    /// One frame: fires when the window shows its launch content, otherwise asks again.
    package func frame(_ tick: FrameTick) {
        guard case .waiting = state else {
            return
        }
        switch readiness() {
        case .waiting:
            scheduler.requestFrame(for: self)
        case .shown(let rooms):
            state = .fired
            interval.end()
            fired(rooms)
        }
    }
}

/// Whether the window shows its launch content.
nonisolated package enum FirstFrameReadiness: Sendable, Equatable {
    /// Not yet: the room list's first page has not been applied.
    case waiting
    /// It does, with this many room rows (zero for an empty account, the unreadable state or the sign-in form).
    case shown(rooms: Int)
}

/// Whether a gate fired.
nonisolated private enum GateState {
    /// Not yet.
    case waiting
    /// Yes.
    case fired
}
