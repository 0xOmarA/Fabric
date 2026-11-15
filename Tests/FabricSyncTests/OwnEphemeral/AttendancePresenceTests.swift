import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// Presence follows whether the person is using the Mac (`PresenceAttendance`, `AttendancePresence`; DESIGN 3.24.2):
/// online while there was input in the last ten minutes and the screen is unlocked, away from the tenth minute
/// without input or at once when the screen locks or the Mac sleeps, online again at the next input; the server hears
/// each change once, never again while it holds. A person who does not show when they are online sends nothing, nor
/// does an account whose server keeps no presence. Every clock is one manual time source, and the time since the last
/// input is the test's own, never the Mac's.
@Suite(.scratchDirectory)
struct AttendancePresenceTests {
    /// Nine minutes and fifty-nine seconds after the last input the person is still online, read as a request reads it,
    /// and nothing is sent; at ten
    /// minutes they are away and one `unavailable` goes out; another hour without input sends nothing more.
    @Test func tenMinutesWithoutInputGoesAwayOnce() async throws {
        // Arrange
        let rig = try await AttendanceRig.make()

        // Act
        await rig.time.advance(by: .seconds(599))
        let readAtNineFiftyNine = rig.attendance.now()
        await rig.time.settle()
        let atNineFiftyNine = (readAtNineFiftyNine, rig.server.presence)
        await rig.time.advance(by: .seconds(1))
        let atTen = (rig.attendance.current, rig.server.presence)
        await rig.time.advance(by: .seconds(3_600))

        // Assert
        #expect(atNineFiftyNine.0 == .present)
        #expect(atNineFiftyNine.1 == [])
        #expect(atTen.0 == .away)
        #expect(atTen.1 == ["unavailable"])
        #expect(rig.server.presence == ["unavailable"])
        rig.stop()
    }

    /// Away after ten minutes, the person touches the Mac: within the next reading of the idle time they are online
    /// again, with one `online`, and nothing more while they keep using it.
    @Test func inputBringsThePersonOnlineOnce() async throws {
        // Arrange
        let rig = try await AttendanceRig.make()
        await rig.time.advance(by: .seconds(600))
        let away = rig.server.presence

        // Act
        await rig.time.advance(by: .seconds(2))
        rig.input.touch()
        await rig.time.advance(by: PresenceAttendance.recheckWhileIdle)
        let back = (rig.attendance.current, rig.server.presence)
        for _ in 0..<5 {
            await rig.time.advance(by: .seconds(60))
            rig.input.touch()
        }

        // Assert
        #expect(away == ["unavailable"])
        #expect(back.0 == .present)
        #expect(back.1 == ["unavailable", "online"])
        #expect(rig.server.presence == ["unavailable", "online"])
        rig.stop()
    }

    /// A lock makes the person away at once, with one `unavailable` and no time passing; twenty minutes locked send
    /// nothing more; the unlock, with the input that unlocked, brings one `online`. Sleep and wake do the same.
    @Test(arguments: [
        (AttendanceSessionChange.sessionInactive, AttendanceSessionChange.sessionActive), (.willSleep, .didWake),
    ])
    func lockGoesAwayAtOnce(_ leave: AttendanceSessionChange, _ back: AttendanceSessionChange) async throws {
        // Arrange
        let rig = try await AttendanceRig.make()
        await rig.time.advance(by: .seconds(60))

        // Act
        rig.attendance.sessionChanged(leave)
        await rig.time.settle()
        let atLock = (rig.attendance.current, rig.server.presence)
        await rig.time.advance(by: .seconds(1_200))
        let locked = rig.server.presence
        rig.input.touch()
        rig.attendance.sessionChanged(back)
        await rig.time.settle()

        // Assert
        #expect(atLock.0 == .away)
        #expect(atLock.1 == ["unavailable"])
        #expect(locked == ["unavailable"])
        #expect(rig.attendance.current == .present)
        #expect(rig.server.presence == ["unavailable", "online"])
        rig.stop()
    }

    /// A person who switched Show when I'm online off, or chose away, sends nothing through ten minutes without input,
    /// the input after it, a lock and an unlock, while the attendance itself changes each time.
    @Test(arguments: [OwnPresence.offline, .unavailable])
    func presenceOffSendsNothing(_ chosen: OwnPresence) async throws {
        // Arrange
        let rig = try await AttendanceRig.make(chosen: chosen)

        // Act
        let changes = await rig.walkThroughEveryChange()

        // Assert
        #expect(changes == [.away, .present, .away, .present])
        #expect(rig.server.presence == [])
        rig.stop()
    }

    /// An account whose server reported no one online or away (a server with presence switched off sends no
    /// presence, or reports everyone offline) gets no presence request through the same changes.
    @Test(arguments: [ServerReports.none, .everyoneOffline])
    func serverWithoutPresenceGetsNoRequest(_ reports: ServerReports) async throws {
        // Arrange
        let rig = try await AttendanceRig.make(reports: reports)

        // Act
        let changes = await rig.walkThroughEveryChange()

        // Assert
        #expect(changes == [.away, .present, .away, .present])
        #expect(rig.server.presence == [])
        rig.stop()
    }

    /// The same changes for a person who shows when they are online, on a server that keeps presence, send exactly one
    /// request each, in order: the walk the two tests above run sends nothing only because of what they set.
    @Test func everyChangeSendsOneRequest() async throws {
        // Arrange
        let rig = try await AttendanceRig.make()

        // Act
        let changes = await rig.walkThroughEveryChange()

        // Assert
        #expect(changes == [.away, .present, .away, .present])
        #expect(rig.server.presence == ["unavailable", "online", "unavailable", "online"])
        rig.stop()
    }

    /// The request keeps the status message the server holds for the person, which a request without one would clear.
    @Test func theRequestKeepsTheStatusMessage() async throws {
        // Arrange
        let rig = try await AttendanceRig.make(status: "In a meeting")

        // Act
        await rig.time.advance(by: .seconds(600))

        // Assert
        #expect(rig.server.presence == ["unavailable"])
        #expect(rig.server.presenceBodies.first?.contains("\"status_msg\":\"In a meeting\"") == true)
        rig.stop()
    }

    /// The background part's attendance is away from the start and stays so whatever the session does, and its loop
    /// ends at once: nothing it runs judges or sends.
    @Test func theBackgroundPartAloneIsAway() async {
        // Arrange
        let attendance = PresenceAttendance.fixed(.away)
        let time = ManualTimeSource()
        let generation = attendance.changes.generation

        // Act
        await attendance.run(clock: .continuous(of: time.timeSource))
        attendance.sessionChanged(.sessionActive)
        attendance.sessionChanged(.didWake)

        // Assert
        #expect(attendance.current == .away)
        #expect(attendance.changes.generation == generation)
        #expect(time.sleeperCount == 0)
    }

    /// A timer runs only while a change could be told: present, one deadline at the tenth minute; away for want of
    /// input, a re-reading every 30 seconds that may come up to 10 seconds late; locked, none. With presence off, chosen away, or a server that keeps no
    /// presence, no timer runs in any of those states, and a request reads the judgement itself.
    @Test(arguments: [
        (OwnPresence?.none, ServerReports.someoneOnline, true), (.offline, .someoneOnline, false), (.unavailable, .someoneOnline, false),
        (.none, .none, false), (.none, .everyoneOffline, false),
    ])
    func theTimerRunsOnlyWhileAChangeCanBeTold(_ chosen: OwnPresence?, _ reports: ServerReports, _ timed: Bool) async throws {
        // Arrange
        let rig = try await AttendanceRig.make(chosen: chosen, reports: reports)

        // Act
        let present = (rig.time.sleeperCount, rig.time.nextDeadline?.after)
        await rig.time.advance(by: PresenceAttendance.idleAfter)
        let away = rig.attendance.now()
        await rig.time.settle()
        let idle = (rig.time.sleeperCount, rig.time.nextDeadline?.after, rig.time.sleepers.first?.tolerance)
        rig.attendance.sessionChanged(.sessionInactive)
        await rig.time.settle()
        let locked = rig.time.sleeperCount

        // Assert
        #expect(away == .away)
        #expect(present.0 == (timed ? 1 : 0))
        #expect(present.1 == (timed ? PresenceAttendance.idleAfter : nil))
        #expect(idle.0 == (timed ? 1 : 0))
        #expect(idle.1 == (timed ? .seconds(30) : nil))
        #expect(idle.2 == (timed ? .seconds(10) : nil))
        #expect(locked == 0)
        rig.stop()
    }

    /// An account whose server had reported no presence arms no timer; the first report of someone online starts the
    /// timer, as it shows the server keeps presence.
    @Test func aReportOfSomeoneOnlineStartsTheTimer() async throws {
        // Arrange
        let rig = try await AttendanceRig.make(reports: .none)
        let before = rig.time.sleeperCount

        // Act
        _ = rig.ephemeral.merge(
            fetched: PresenceReport(
                state: "online", currentlyActive: true, lastActive: .notReported, statusMessage: nil, displayName: nil, avatarURL: nil,
                received: rig.time.continuous.continuousInstant),
            for: UnreadFixture.bob)
        await rig.time.settle()

        // Assert
        #expect(before == 0)
        #expect(rig.time.sleeperCount == 1)
        rig.stop()
    }

    /// A test copy whose stand-in person decides ignores the Mac's own lock and sleep: the person stays present, and
    /// nothing is sent.
    @Test func aStandInIgnoresTheMacsOwnLockAndSleep() async throws {
        // Arrange
        let rig = try await AttendanceRig.make(session: .standIn)

        // Act
        rig.attendance.sessionChanged(.sessionInactive)
        rig.attendance.sessionChanged(.willSleep)
        await rig.time.settle()

        // Assert
        #expect(rig.attendance.now() == .present)
        #expect(rig.server.presence == [])
        rig.stop()
    }
}

/// What the account's server reported of presence before the walk.
enum ServerReports: Sendable, CustomTestStringConvertible {
    /// Someone online: the server keeps presence.
    case someoneOnline
    /// Nothing.
    case none
    /// Everyone offline, as Synapse with presence switched off answers a read.
    case everyoneOffline

    /// The name in the test list.
    var testDescription: String {
        switch self {
        case .someoneOnline: "someone online"
        case .none: "no report"
        case .everyoneOffline: "everyone offline"
        }
    }
}

/// An attendance over the test's own input and clock, its loop and the account's publisher running as tracked tasks of
/// one manual time source, sending to a scripted server.
struct AttendanceRig {
    /// The store and the scripted server.
    let harness: EphemeralHarness
    /// The clocks.
    var time: ManualTimeSource { harness.time }
    /// The server.
    var server: ScriptedEphemeralServer { harness.server }
    /// The person's input.
    let input: ClockedInput
    /// The attendance.
    let attendance: PresenceAttendance
    /// The account's presence reports.
    let ephemeral: EphemeralState
    /// The loop, the publisher and its follower of the reports.
    let tasks: [Task<Void, Never>]

    /// A rig whose person last touched the Mac now, with `chosen` stored as their choice (none: shown online), and the
    /// server's `reports` and `status` message in the account's reports.
    static func make(
        chosen: OwnPresence? = nil, reports: ServerReports = .someoneOnline, status: String? = nil, session: AttendanceSession = .followed
    ) async throws -> AttendanceRig {
        let harness = try await EphemeralHarness.make(room: try RoomId("!attendance:example.org"))
        if let chosen {
            try await harness.submitThenImport([SetPresenceCommand(presence: chosen)])
        }
        let ephemeral = EphemeralState()
        let received = harness.time.continuous.continuousInstant
        let report: (UserId, String)? =
            switch reports {
            case .someoneOnline: (UnreadFixture.me, "online")
            case .everyoneOffline: (UnreadFixture.bob, "offline")
            case .none: nil
            }
        if let (user, state) = report {
            _ = ephemeral.merge(
                fetched: PresenceReport(
                    state: state, currentlyActive: nil, lastActive: .notReported, statusMessage: status, displayName: nil, avatarURL: nil,
                    received: received),
                for: user)
        }
        let input = ClockedInput(clock: harness.time.continuous)
        let attendance = PresenceAttendance(input: input, session: session)
        let publisher = AttendancePresence(
            attendance: attendance, user: UnreadFixture.me, account: harness.fixture.schema.store.account, sender: harness.server,
            readers: harness.fixture.readers, ephemeral: ephemeral)
        let clock = OpenedClock.continuous(of: harness.time.timeSource)
        let changes = ephemeral.changes()
        let tasks = [
            harness.time.activity.root("attendance") { await attendance.run(clock: clock) },
            harness.time.activity.root("attendance.publisher") { await publisher.run() },
            harness.time.activity.root("attendance.demand") { await publisher.followDemand(changes) },
        ]
        await harness.time.settle()
        return AttendanceRig(harness: harness, input: input, attendance: attendance, ephemeral: ephemeral, tasks: tasks)
    }

    /// Ten minutes without input, input, a lock, then an unlock with input: the attendance after each, read as a
    /// request about to go out reads it (where no timer runs, the next request is what notices the change).
    func walkThroughEveryChange() async -> [Attendance] {
        var seen: [Attendance] = []
        await time.advance(by: .seconds(600))
        seen.append(attendance.now())
        await time.settle()
        input.touch()
        await time.advance(by: PresenceAttendance.recheckWhileIdle)
        seen.append(attendance.now())
        await time.settle()
        attendance.sessionChanged(.sessionInactive)
        await time.settle()
        seen.append(attendance.current)
        input.touch()
        attendance.sessionChanged(.sessionActive)
        await time.settle()
        seen.append(attendance.current)
        return seen
    }

    /// Ends the loop and the publisher.
    func stop() {
        tasks.forEach { $0.cancel() }
    }
}

/// The person's input as the test makes it: the time since the last `touch()` on the test's manual clock.
final class ClockedInput: InputIdleSource {
    /// The clock.
    private let clock: ManualClock
    /// The instant of the last input.
    private let last: Mutex<ManualClock.Instant>

    /// Input at the clock's present instant.
    init(clock: ManualClock) {
        self.clock = clock
        last = Mutex(clock.now)
    }

    /// Input now.
    func touch() {
        let now = clock.now
        last.withLock { $0 = now }
    }

    /// The time since the last input.
    func idleNow() -> Duration {
        let last = last.withLock { $0 }
        return last.duration(to: clock.now)
    }
}
