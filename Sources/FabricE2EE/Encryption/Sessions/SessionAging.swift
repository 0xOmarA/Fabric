internal import FabricCore
internal import FabricCrypto
internal import Synchronization

/// How an outbound session's age is told against its rotation period (spec, EI 1.19, E9), so the period never ends
/// later than the room's settings say, whichever clock tells the time.
///
/// On the homeserver's clock the stored `createdAt` is on the same clock as `now`. While the Mac's clock stands in
/// (`HomeserverReading.macStandIn`) a stored instant may be on the server's clock, and the two may be any distance
/// apart, so it cannot be compared with `now` without the period possibly coming out long. Then the age is counted on
/// the continuous clock from the session's creation in this process (`StandInSessions`), and a session this process
/// did not create while standing in has an unknown age, so it rotates: early is safe, late is not. A session created
/// while standing in is stored with the epoch as `createdAt`, so a later reader on any clock finds its period elapsed.
///
/// ```swift
/// guard let aging = SessionAging(reading: clock.reading(), standIns: context.standIns) else { return .waiting(...) }
/// if aging.periodElapsed(of: stored) { ... }
/// ```
struct SessionAging: Sendable {
    /// Which clock tells the time.
    private let basis: Basis

    /// The aging for `reading`, recording stand-in sessions in `standIns`; nil while the time is unknown.
    init?(reading: HomeserverReading, standIns: StandInSessions) {
        switch reading {
        case .unknown: return nil
        case .server(let now): basis = .server(now)
        case .macStandIn(let now): basis = .standIn(now, standIns)
        }
    }

    /// The time now on whichever clock tells it.
    var now: ServerInstant {
        switch basis {
        case .server(let now), .standIn(let now, _): now
        }
    }

    /// The `createdAt` a session created now is stored with: now on the server's clock, the epoch under a stand-in.
    var creationStamp: ServerInstant {
        switch basis {
        case .server(let now): now
        case .standIn: ServerInstant(milliseconds: 0)
        }
    }

    /// Records that the session `id` was created now.
    func created(_ id: FabricCrypto.MegolmSessionId) {
        if case .standIn(_, let standIns) = basis {
            standIns.record(id)
        }
    }

    /// Whether `stored`'s rotation period has passed, or cannot be shown not to have.
    func periodElapsed(of stored: StoredOutboundSession) -> Bool {
        let period = Duration.milliseconds(stored.rotation.periodMilliseconds)
        switch basis {
        case .server(let now):
            return stored.createdAt.advanced(by: period) <= now
        case .standIn(_, let standIns):
            guard let age = standIns.age(of: stored.sessionId) else {
                return true
            }
            return age >= period
        }
    }

    /// Which clock tells the time.
    private enum Basis: Sendable {
        /// The homeserver's.
        case server(ServerInstant)
        /// The Mac's, standing in; ages come from the record of this process's stand-in sessions.
        case standIn(ServerInstant, StandInSessions)
    }
}

/// The outbound sessions this process created while the Mac's clock stood in for the homeserver's, with when each was
/// created on the continuous clock (`SessionAging`). In memory only: after a relaunch none is known, so each rotates.
package final class StandInSessions: Sendable {
    /// The continuous clock ages are measured on.
    private let clock: OpenedClock
    /// Each session's creation.
    private let created = Mutex<[FabricCrypto.MegolmSessionId: ClockReading]>([:])

    /// An empty record measuring on `clock`.
    init(clock: OpenedClock) {
        self.clock = clock
    }

    /// Records that `id` was created now. A transaction that rolls back leaves an entry no session has, which is
    /// never read.
    func record(_ id: FabricCrypto.MegolmSessionId) {
        let now = clock.now
        created.withLock { $0[id] = now }
    }

    /// How long ago `id` was created, if this process created it while standing in.
    func age(of id: FabricCrypto.MegolmSessionId) -> Duration? {
        let now = clock.now
        return created.withLock { $0[id] }.map { $0.duration(to: now) }
    }
}
