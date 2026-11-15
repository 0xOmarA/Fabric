import FabricCore
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Which process judges whether the person is at the Mac (`RuntimeEnvironment.attendance`, PN 1.3.6): the app from the
/// session's input idle time and its lock and sleep, the background part never: running alone, with no window and
/// nobody using Fabric, it is away whatever the session does, so its `/sync` never says `online`.
@Suite(.serialized, .scratchDirectory)
struct AttendanceRoleTests {
    /// The background part's attendance is away from its start, and an unlock or a wake leaves it away.
    @Test func theBackgroundPartAloneIsAway() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent, time: ManualTimeSource().timeSource)
        let attendance = unit.environment.attendance

        // Act
        let first = attendance.now()
        attendance.sessionChanged(.sessionActive)
        attendance.sessionChanged(.didWake)

        // Assert
        #expect(first == .away)
        #expect(attendance.now() == .away)
    }

    /// The app's attendance follows the session: present with recent input, away at a lock, present at the unlock.
    @Test func theAppFollowsTheSession() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .app, time: ManualTimeSource().timeSource)
        let attendance = unit.environment.attendance

        // Act
        let first = attendance.now()
        attendance.sessionChanged(.sessionInactive)
        let locked = attendance.now()
        attendance.sessionChanged(.sessionActive)

        // Assert
        #expect(first == .present)
        #expect(locked == .away)
        #expect(attendance.now() == .present)
    }

    /// The operating-system events that make the person away or back reach the attendance as its session changes, and
    /// no other event does (a display that sleeps comes with a lock or with the input stopping).
    @Test(arguments: [
        (SystemEvent.sessionInactive, AttendanceSessionChange?.some(.sessionInactive)), (.sessionActive, .sessionActive),
        (.willSleep, .willSleep), (.didWake, .didWake), (.displaysAsleep, nil), (.displaysAwake, nil), (.path(.unsatisfied), nil),
    ])
    func sessionEventsReachTheAttendance(_ event: SystemEvent, _ change: AttendanceSessionChange?) {
        // Arrange
        let expected = change

        // Act
        let reached = event.attendanceChange

        // Assert
        #expect(reached == expected)
    }
}
