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
/// Every request about to go out reads the judgement fresh (`now()`), so a `/sync` says the right thing whether or not
/// a timer ran. `run(clock:)` arms a timer only while some account needs the change told at once (`setDemand(_:for:)`:
/// the person shows when they are online and the account's server keeps presence): one deadline at the instant the
/// last input turns ten minutes old while present, and while away for want of input a re-reading of the idle time every
/// `recheckWhileIdle`, with `recheckLeeway` of leeway so the Mac wakes for it together with other work, which is how
/// the next input is noticed without watching events. In every other state, locked or asleep, presence off, a server
/// without presence or no account at all, it arms no timer and waits for a session change or a change of the demand.
/// `current` is the judgement as last published; `changes` moves once per change of it, never while it holds, so what
/// follows it acts once per change. The background part runs alone with nobody using Fabric, so it is `away`
/// throughout (`.fixed(.away)`). A test copy whose stand-in person decides (`AttendanceSession.standIn`) ignores the
/// Mac's own lock and sleep, as it ignores the Mac's own input.
///
/// ```swift
/// let attendance = PresenceAttendance(input: SystemInputIdle())
/// group.addTask { await attendance.run(clock: .continuous(of: time)) }
/// attendance.setDemand(true, for: account)    // the timers run from now on
/// attendance.sessionChanged(.sessionInactive) // away, once
/// attendance.current                          // .away
/// ```
package final class PresenceAttendance: Sendable {
    /// Ten minutes without input makes the person away, as Slack's desktop app marks a person away.
    package static let idleAfter: Duration = .seconds(600)
    /// How often the idle time is read again while the person is away for want of input, to notice the next input.
    package static let recheckWhileIdle: Duration = .seconds(30)
    /// How late that re-reading may come, so the system can wake for it together with other timers.
    package static let recheckLeeway: Duration = .seconds(10)
    /// The shortest wait before the next judgement while present: a reading a hair short of the threshold never makes
    /// the loop spin.
    private static let shortestWait: Duration = .milliseconds(250)

    /// Where the judgement comes from.
    private let source: AttendanceSource
    /// Whose lock and sleep count.
    private let session: AttendanceSession
    /// The session's state, the accounts that need the timers and the judgement as last published.
    private let state: Mutex<AttendanceState>
    /// Moves on every lock, unlock, sleep and wake and every change of the demand, so `run` judges at once.
    private let wakes = WakeSignal()
    /// Moves once per change of `current`.
    package let changes = WakeSignal()

    /// The person as `input` shows them, judged now: present unless the last input is ten minutes old; the Mac's own
    /// lock and sleep count unless `session` says a stand-in person decides.
    package init(input: any InputIdleSource, session: AttendanceSession = .followed) {
        source = .input(input)
        self.session = session
        let first: Attendance = input.idleNow() >= Self.idleAfter ? .away : .present
        state = Mutex(AttendanceState(session: SessionStanding(), demand: [], published: first))
    }

    /// A judgement that never changes: `away` for the background part, which runs while nobody uses Fabric; `present`
    /// for parts whose test is not about attendance.
    private init(fixed: Attendance) {
        source = .fixed(fixed)
        session = .standIn
        state = Mutex(AttendanceState(session: SessionStanding(), demand: [], published: fixed))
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

    /// Records a change of the session (a lock, a switch of session, sleep or wake) and judges again at once; a stand-in
    /// person ignores it.
    package func sessionChanged(_ change: AttendanceSessionChange) {
        guard case .followed = session else {
            return
        }
        state.withLock { $0.session.apply(change) }
        wakes.notify()
        judge()
    }

    /// Records whether `account` needs a change told at once (the person shows when they are online there and its
    /// server keeps presence): the timers run while any account does.
    package func setDemand(_ wanted: Bool, for account: AccountKey) {
        let changed = state.withLock { state -> Bool in
            wanted ? state.demand.insert(account).inserted : state.demand.remove(account) != nil
        }
        if changed {
            wakes.notify()
        }
    }

    /// Judges now, publishes the judgement when it changed and returns the timer the next judgement needs: a deadline
    /// when the last input turns `idleAfter` old while present, a re-reading every `recheckWhileIdle` while away for want
    /// of input, and none while the session alone keeps the person away (only a session change can end that), while no
    /// account needs the timers, or for a fixed judgement.
    @discardableResult
    package func judge() -> AttendanceTimer {
        guard case .input(let input) = source else {
            return .none
        }
        let idle = input.idleNow()
        let (timer, changed): (AttendanceTimer, Bool) = state.withLock { state in
            let (next, timer): (Attendance, AttendanceTimer) =
                if state.session.keepsAway {
                    (.away, .none)
                } else if idle >= Self.idleAfter {
                    (.away, .recheck)
                } else {
                    (.present, .deadline(after: max(Self.idleAfter - idle, Self.shortestWait)))
                }
            let wanted = state.demand.isEmpty ? .none : timer
            guard state.published != next else {
                return (wanted, false)
            }
            state.published = next
            return (wanted, true)
        }
        if changed {
            changes.notify()
        }
        return timer
    }

    /// Judges whenever the judgement can change, until the task is cancelled, with the timer `judge()` asks for and
    /// none when it asks for none. A fixed judgement returns at once.
    package func run(clock: OpenedClock) async {
        guard case .input = source else {
            return
        }
        while !Task.isCancelled {
            let generation = wakes.generation
            switch judge() {
            case .none:
                await wakes.wait(since: generation)
            case .deadline(let after):
                if case .cancelled = await clock.wait(for: after, or: wakes, since: generation) {
                    return
                }
            case .recheck:
                if case .cancelled = await clock.wait(for: Self.recheckWhileIdle, or: wakes, since: generation, leeway: .upTo(Self.recheckLeeway)) {
                    return
                }
            }
        }
    }
}

/// The timer the attendance's next judgement needs.
package enum AttendanceTimer: Sendable, Equatable {
    /// None: only a session change or a change of the demand can change the judgement, or nobody needs it told at once.
    case none
    /// A deadline this far ahead, when the last input turns ten minutes old.
    case deadline(after: Duration)
    /// A re-reading of the idle time after `PresenceAttendance.recheckWhileIdle`, with its leeway.
    case recheck
}

/// Whose lock and sleep the attendance follows.
package enum AttendanceSession: Sendable, Equatable {
    /// The Mac's own, as the operating system reports them.
    case followed
    /// None: a test copy's stand-in person decides, through the input idle time it gives, and the Mac's own lock and
    /// sleep, the owner's, never reach it.
    case standIn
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
    /// The accounts that need a change told at once.
    var demand: Set<AccountKey>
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
