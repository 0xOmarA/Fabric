import FabricCore
import FabricSync
import FabricTestTime
import Testing

/// The digest audit's hourly pacing (DC 4.1) runs on the injected continuous clock (backbone 3.7), never on the
/// system clock behind it, so a host's or a test's clock decides when the next room may be audited.
struct AuditPacingClockTests {
    /// An hour after the last audited room on the process clock, an idle app may audit the next room even though
    /// almost no system time has passed.
    @Test func nextRoomIsAdmittedAnHourLaterOnTheInjectedClock() async {
        // Arrange
        let time = ManualTimeSource()
        let pacing = IdleAuditPacing(idle: LongIdle(), time: time.timeSource)
        pacing.audited()
        await time.advance(by: .seconds(3_600))

        // Act
        let admission = pacing.admission()

        // Assert
        #expect(admission == .admitted)
    }
}

/// Input idle for ten minutes, past the audit's five-minute threshold.
private struct LongIdle: InputIdleSource {
    /// Ten minutes.
    func idleNow() -> Duration {
        .seconds(600)
    }
}
