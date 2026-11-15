package import FabricCore
internal import Synchronization

/// Whether the person is using the Mac, which is what their presence tells others while they show when they are
/// online (DESIGN 3.24.2, as Slack's active and away).
package enum Attendance: Sendable, Equatable {
    /// Keyboard or pointer input within `PresenceAttendance.idleAfter`, the screen unlocked and the Mac awake: `online`.
    case present
    /// No input for `PresenceAttendance.idleAfter`, the screen locked or another session in front, or the Mac asleep;
    /// also the background part running alone: `unavailable`.
    case away
}

/// Whether the person is at the Mac, judged from the session's input idle time and its lock and sleep, once per change.
///
/// The person is `present` while the last keyboard, pointer or trackpad input anywhere in the login session is less
/// than ten minutes old, the screen is unlocked, this session is in front and the Mac awake; `away` from the tenth
/// minute without input, at once when the screen locks, another session comes in front or the Mac goes to sleep, and
/// present again at the next input. The input idle time is read from an `InputIdleSource`
/// (`CGEventSource.secondsSinceLastEventType` on the combined session state in the app), which needs no permission and
/// shows no prompt; nothing taps or monitors events.
///
/// `run(clock:)` judges again only when something can have changed it: at the instant the last input turns ten minutes
/// old, at each lock, unlock, sleep or wake (`sessionChanged(_:)`), and while the person is away for want of input,
/// every `recheckWhileIdle`, which is how the next input is noticed without watching events. `current` is the judgement
/// as last published; `changes` moves once per change of it, never while it holds, so what follows it acts once per
/// change. The background part runs alone with nobody using Fabric, so it is `away` throughout (`.fixed(.away)`).
///
/// ```swift
/// let attendance = PresenceAttendance(input: SystemInputIdle())
/// group.addTask { await attendance.run(clock: .continuous(of: time)) }
/// attendance.sessionChanged(.screenLocked)    // away, once
/// attendance.current                          // .away
/// ```
package final class PresenceAttendance: Sendable {
    /// Ten minutes without input makes the person away, as Slack's desktop app marks a person away.
    package static let idleAfter: Duration = .seconds(600)
    /// How often the idle time is read again while the person is away for want of input, to notice the next input.
    package static let recheckWhileIdle: Duration = .seconds(5)
    /// The shortest wait before the next judgement while present: a reading a hair short of the threshold never makes
    /// the loop spin.
    private static let shortestWait: Duration = .milliseconds(250)

    /// Where the judgement comes from.
    private let source: AttendanceSource
    /// The session's state and the judgement as last published.
    private let state: Mutex<AttendanceState>
    /// Moves on every lock, unlock, sleep and wake, so `run` judges at once.
    private let sessionSignal = WakeSignal()
    /// Moves once per change of `current`.
    package let changes = WakeSignal()

    /// The person as `input` shows them, judged now: present unless the last input is ten minutes old.
    package init(input: any InputIdleSource) {
        source = .input(input)
        let first: Attendance = input.idleNow() >= Self.idleAfter ? .away : .present
        state = Mutex(AttendanceState(session: SessionStanding(), published: first))
    }

    /// A judgement that never changes: `away` for the background part, which runs while nobody uses Fabric; `present`
    /// for parts whose test is not about attendance.
    private init(fixed: Attendance) {
        source = .fixed(fixed)
        state = Mutex(AttendanceState(session: SessionStanding(), published: fixed))
    }

    /// A judgement fixed at `attendance`.
    package static func fixed(_ attendance: Attendance) -> PresenceAttendance {
        PresenceAttendance(fixed: attendance)
    }

    /// The judgement as last published.
    package var current: Attendance {
        state.withLock { $0.published }
    }

    /// The judgement read now: what a request about to go out says. It publishes a change it finds, as `run` would at
    /// its next judgement, so the request and the one-off notice of the change agree.
    package func now() -> Attendance {
        judge()
        return current
    }

    /// Records a change of the session (a lock, a switch of session, sleep or wake) and judges again at once.
    package func sessionChanged(_ change: AttendanceSessionChange) {
        state.withLock { $0.session.apply(change) }
        sessionSignal.notify()
        _ = judge()
    }

    /// Judges now, publishes the judgement when it changed and returns how long the next judgement can wait: until
    /// the last input turns `idleAfter` old while present, `recheckWhileIdle` while away for want of input, and nil
    /// while the session alone keeps the person away (only a session change can end that) or the judgement is fixed.
    @discardableResult
    package func judge() -> Duration? {
        guard case .input(let input) = source else {
            return nil
        }
        let idle = input.idleNow()
        let (wait, changed): (Duration?, Bool) = state.withLock { state in
            let (next, wait): (Attendance, Duration?) =
                if state.session.keepsAway {
                    (.away, nil)
                } else if idle >= Self.idleAfter {
                    (.away, Self.recheckWhileIdle)
                } else {
                    (.present, max(Self.idleAfter - idle, Self.shortestWait))
                }
            guard state.published != next else {
                return (wait, false)
            }
            state.published = next
            return (wait, true)
        }
        if changed {
            changes.notify()
        }
        return wait
    }

    /// Judges whenever the judgement can change, until the task is cancelled. A fixed judgement returns at once.
    package func run(clock: OpenedClock) async {
        guard case .input = source else {
            return
        }
        while !Task.isCancelled {
            let generation = sessionSignal.generation
            let wait = judge() ?? Self.untilSessionChanges
            if case .cancelled = await clock.wait(for: wait, or: sessionSignal, since: generation) {
                return
            }
        }
    }

    /// How long a judgement the session alone decides waits before it is read again, if no session change comes first.
    private static let untilSessionChanges: Duration = .seconds(3_600)
}

/// One change of the session that `PresenceAttendance` hears of.
package enum AttendanceSessionChange: Sendable, Equatable {
    /// The screen locked or another user's session came in front.
    case sessionInactive
    /// This session is in front again, unlocked.
    case sessionActive
    /// The Mac is going to sleep.
    case willSleep
    /// The Mac woke.
    case didWake
}

/// What the attendance is judged from.
private enum AttendanceSource: Sendable {
    /// The session's input idle time, its lock and its sleep.
    case input(any InputIdleSource)
    /// Nothing: always this.
    case fixed(Attendance)
}

/// The session's state and the published judgement.
private struct AttendanceState: Sendable {
    /// Lock, session switch and sleep.
    var session: SessionStanding
    /// The judgement as last published.
    var published: Attendance
}

/// Whether the session keeps the person away whatever the input: locked or switched away, or asleep.
private struct SessionStanding: Sendable, Equatable {
    /// The screen is locked or another session is in front.
    var inactive = false
    /// The Mac sleeps.
    var asleep = false

    /// Whether either holds.
    var keepsAway: Bool {
        inactive || asleep
    }

    /// Applies one change.
    mutating func apply(_ change: AttendanceSessionChange) {
        switch change {
        case .sessionInactive: inactive = true
        case .sessionActive: inactive = false
        case .willSleep: asleep = true
        case .didWake: asleep = false
        }
    }
}
