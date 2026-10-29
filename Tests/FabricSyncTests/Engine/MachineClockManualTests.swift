import FabricCore
import FabricSync
import FabricTestTime
import Testing

/// `MachineClock.manual(epoch:bootSession:)` (backbone 2.3, CR-W13-37): a host or a test on a manual clock stamps a sync
/// receipt as the shared epoch plus the manual clock's distance from the epoch's origin, so the hosts of one test,
/// which share the epoch and advance together, stamp receipts that compare across processes as the machine's clock
/// makes them compare in production. Nothing real is read: every reading below is a manual clock's.
struct MachineClockManualTests {
    /// The machine's boot session the stamps carry.
    private static let boot: [UInt8] = Array(repeating: 7, count: 16)

    /// Ninety seconds after the epoch's origin, the stamp is the epoch's five seconds since boot plus ninety.
    @Test func stampIsTheEpochPlusTheManualClocksDistance() async {
        // Arrange
        let time = ManualTimeSource()
        let epoch = MachineEpoch(nanosecondsSinceBoot: 5_000_000_000, origin: time.timeSource.continuousNow)
        let machine = MachineClock.manual(epoch: epoch, bootSession: Self.boot)
        await time.advance(by: .seconds(90))

        // Act
        let stamp = machine.stamp(time.timeSource.continuousNow)

        // Assert
        #expect(stamp == .machine(MachineReceipt(bootSession: Self.boot, nanoseconds: 95_000_000_000)))
    }

    /// Two hosts with their own manual clocks share one epoch: a receipt the first stamps ten seconds in and one the
    /// second stamps seventy seconds in are sixty seconds apart, the window a handover from the first to the second
    /// observes.
    @Test func hostsSharingAnEpochStampOneTimeline() async {
        // Arrange
        let first = ManualTimeSource()
        let second = ManualTimeSource()
        let shared: Int64 = 1_000_000_000_000
        let firstMachine = MachineClock.manual(
            epoch: MachineEpoch(nanosecondsSinceBoot: shared, origin: first.timeSource.continuousNow), bootSession: Self.boot)
        let secondMachine = MachineClock.manual(
            epoch: MachineEpoch(nanosecondsSinceBoot: shared, origin: second.timeSource.continuousNow), bootSession: Self.boot)
        await first.advance(by: .seconds(10))
        await second.advance(by: .seconds(70))

        // Act
        let earlier = firstMachine.stamp(first.timeSource.continuousNow)
        let later = secondMachine.stamp(second.timeSource.continuousNow)

        // Assert
        guard case .machine(let from) = earlier, case .machine(let to) = later else {
            Issue.record("a manual stamp was unstamped: \(earlier), \(later)")
            return
        }
        #expect(from.window(to: to) == .continuous(span: .seconds(60)))
    }

    /// A stamp whose sum leaves the 64-bit range of nanoseconds is unstamped rather than wrapped.
    @Test func stampPastTheNanosecondRangeIsUnstamped() async {
        // Arrange
        let time = ManualTimeSource()
        let epoch = MachineEpoch(nanosecondsSinceBoot: Int64.max - 1_000, origin: time.timeSource.continuousNow)
        let machine = MachineClock.manual(epoch: epoch, bootSession: Self.boot)
        await time.advance(by: .seconds(1))

        // Act
        let stamp = machine.stamp(time.timeSource.continuousNow)

        // Assert
        #expect(stamp == .unstamped)
    }
}
