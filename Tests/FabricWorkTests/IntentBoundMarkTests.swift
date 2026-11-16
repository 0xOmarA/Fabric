import FabricCore
import FabricWork
import Testing

/// How long an act has waited for a connection (`IntentBoundMark.waited(at:bound:)`, DESIGN 3.12.3), on the machine's
/// continuous clock within a boot and carried across a restart. Each case is one a person or a machine meets: the clock
/// set forward or back by an hour, a day or a year, a sleep, a restart with the Mac off, and a row the version 4 store
/// held, whose instant may have come from a homeserver 21 days from this Mac's clock.
@Suite struct IntentBoundMarkTests {
    /// The bound of a person's act.
    static let hour: Duration = .seconds(3_600)
    /// This Mac's wall clock at the act.
    static let act = ServerInstant(milliseconds: 1_793_005_200_000)
    /// The boot of the act.
    static let boot: [UInt8] = [1]
    /// Another boot.
    static let nextBoot: [UInt8] = [2]
    /// The continuous clock at the act.
    static let up: Duration = .seconds(5_000)

    /// The act's mark.
    static let mark = IntentBoundMark.act(at: BoundReading(machine: BoundMachineTime(boot: boot, sinceBoot: up), wall: act))

    /// A reading in the act's boot `elapsed` on the continuous clock after the act, the wall clock set `shift` from where
    /// the elapsed time would put it.
    static func later(by elapsed: Duration, wallSetBy shift: Duration = .zero) -> BoundReading {
        BoundReading(machine: BoundMachineTime(boot: boot, sinceBoot: up + elapsed), wall: act.advanced(by: elapsed + shift))
    }

    /// Within a boot only the continuous clock counts: an hour less a second has not waited the hour, an hour has; and the
    /// wall clock set forward or back by an hour, a day or a year changes neither.
    @Test(arguments: [Duration.zero, .seconds(3_600), .seconds(86_400), .seconds(31_536_000), .seconds(-3_600), .seconds(-86_400), .seconds(-31_536_000)])
    func withinABootTheWallClockPlaysNoPart(_ shift: Duration) {
        // Arrange
        let shortOfTheHour = Self.later(by: .seconds(3_599), wallSetBy: shift)
        let atTheHour = Self.later(by: .seconds(3_600), wallSetBy: shift)

        // Act
        let short = Self.mark.waited(at: shortOfTheHour, bound: Self.hour)
        let whole = Self.mark.waited(at: atTheHour, bound: Self.hour)

        // Assert
        #expect(short == BoundWait(waited: .seconds(3_599), judge: .continuous))
        #expect(whole == BoundWait(waited: .seconds(3_600), judge: .continuous))
    }

    /// A sleep of an hour is an hour waited: the continuous clock counts it, so it reads the hour when the Mac wakes.
    @Test func anHourAsleepIsAnHourWaited() {
        // Arrange
        let awake = Self.later(by: .seconds(3_600))

        // Act
        let wait = Self.mark.waited(at: awake, bound: Self.hour)

        // Assert
        #expect(wait.waited >= Self.hour)
    }

    /// Ten minutes waited, then a restart with the Mac off for a day and two minutes since the boot: the day counts, from
    /// the wall clock, and the act has waited its hour.
    @Test func aDayOffAcrossARestartCountsAsWaited() {
        // Arrange
        let marked = Self.mark.anchored(at: Self.later(by: .seconds(600)), waited: .seconds(600))
        let after = BoundReading(
            machine: BoundMachineTime(boot: Self.nextBoot, sinceBoot: .seconds(120)), wall: Self.act.advanced(by: .seconds(600 + 86_400 + 120)))

        // Act
        let wait = marked.waited(at: after, bound: Self.hour)

        // Assert
        #expect(wait == BoundWait(waited: .seconds(600 + 86_400 + 120), judge: .acrossRestart(offCounted: true)))
    }

    /// Across a restart, a wall clock that moved forward by a week or more, or moved back, counts nothing for the time
    /// off: only what was waited before and this boot's continuous time count, so a clock set a year forward holds
    /// nothing, and one set back never takes back what was certainly waited.
    @Test(arguments: [Duration.seconds(31_536_000), .seconds(7 * 86_400), .seconds(-86_400), .seconds(-31_536_000)])
    func acrossARestartAWallClockOutsideTheWeekCountsNoTimeOff(_ moved: Duration) {
        // Arrange
        let marked = Self.mark.anchored(at: Self.later(by: .seconds(600)), waited: .seconds(600))
        let after = BoundReading(
            machine: BoundMachineTime(boot: Self.nextBoot, sinceBoot: .seconds(120)), wall: Self.act.advanced(by: .seconds(600 + 120) + moved))

        // Act
        let wait = marked.waited(at: after, bound: Self.hour)

        // Assert
        #expect(wait.judge == .acrossRestart(offCounted: false))
        #expect(wait.waited == .seconds(720))
    }

    /// Across a restart the wall clock may take back only the time off it vouched for: set back before the restart, it reads
    /// less than the act certainly waited (fifty minutes marked, fifteen of this boot), and the certain wait stands, so an
    /// act that really waited past the hour is held, never sent stale.
    @Test func aClockSetBackAcrossARestartNeverTakesBackWhatWasWaited() {
        // Arrange
        let marked = Self.mark.anchored(at: Self.later(by: .seconds(3_000)), waited: .seconds(3_000))
        let after = BoundReading(machine: BoundMachineTime(boot: Self.nextBoot, sinceBoot: .seconds(900)), wall: Self.act.advanced(by: .seconds(1_200)))

        // Act
        let wait = marked.waited(at: after, bound: Self.hour)

        // Assert
        #expect(wait.waited == .seconds(3_900))
        #expect(wait.waited >= Self.hour)
    }

    /// A row the version 4 store held, its instant 21 days from this Mac's clock (a homeserver's estimate, as the scenario
    /// that showed the fault read it): the step gives it the wall clock's wait only up to five minutes short of the hour,
    /// so the upgrade holds nothing; one whose instant is ahead of the clock gets no wait.
    @Test(arguments: [Duration.seconds(-21 * 86_400), .seconds(21 * 86_400), .seconds(-600)])
    func aVersionFourRowIsNeverHeldByTheUpgrade(_ instantFromTheClock: Duration) {
        // Arrange
        let upgraded = IntentBoundMark(since: Self.act.advanced(by: instantFromTheClock), waited: nil, machine: nil, read: nil)

        // Act
        let wait = upgraded.waited(at: Self.later(by: .zero), bound: Self.hour)

        // Assert
        #expect(wait.judge == .upgraded)
        #expect(wait.waited <= Self.hour - IntentBoundMark.upgradeMargin)
        #expect(wait.waited == min(max(.zero, .zero - instantFromTheClock), Self.hour - IntentBoundMark.upgradeMargin))
    }

    /// With no machine clock (the kernel refused `kern.bootsessionuuid`, which no supported macOS does), every judgement
    /// is on the wall clock with the restart's rule: an hour by the wall clock is the hour; the wall clock set forward by
    /// less than a week counts as waited, so the person is asked; set back, it takes back nothing the mark holds.
    @Test(arguments: [(Duration.seconds(3_600), true), (.seconds(3_599), false), (.seconds(600 + 86_400), true), (.seconds(-86_400), false)])
    func withoutAMachineClockTheWallClockJudgesWithinTheWeek(_ moved: Duration, held: Bool) {
        // Arrange
        let marked = IntentBoundMark.act(at: BoundReading(machine: nil, wall: Self.act)).anchored(at: BoundReading(machine: nil, wall: Self.act), waited: .seconds(600))
        let later = BoundReading(machine: nil, wall: Self.act.advanced(by: moved))

        // Act
        let wait = marked.waited(at: later, bound: Self.hour)

        // Assert
        #expect((wait.waited >= Self.hour) == held)
        #expect(wait.waited >= .seconds(600))
    }

    /// A mark is written again only when it is of another boot or of version 4, never within its own boot.
    @Test func onlyAMarkOfAnotherBootIsWrittenAgain() {
        // Arrange
        let sameBoot = Self.later(by: .seconds(60))
        let nextBoot = BoundReading(machine: BoundMachineTime(boot: Self.nextBoot, sinceBoot: .seconds(60)), wall: Self.act)
        let upgraded = IntentBoundMark(since: Self.act, waited: nil, machine: nil, read: nil)

        // Act
        let anchors = [Self.mark.needsAnchor(at: sameBoot), Self.mark.needsAnchor(at: nextBoot), upgraded.needsAnchor(at: sameBoot)]

        // Assert
        #expect(anchors == [false, true, true])
    }
}
