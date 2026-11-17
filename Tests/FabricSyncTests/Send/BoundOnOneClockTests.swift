import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The bound of a person's act runs on one clock that cannot jump (DESIGN 3.12.3, the lead's finding of 2026-11-16): the
/// machine's continuous clock within a boot, carried across a restart. A message made offline is held only once it has
/// waited an hour on that clock: never because the wall clock was set, corrected when the network returned, or moved a
/// year across a restart, and always after an hour asleep or a day with the Mac off. The real kinds run on the harness's
/// manual clocks and its bound clock (`TestBoundClock`).
@Suite(.serialized, .scratchDirectory)
struct BoundOnOneClockTests {
    /// The wall clock set forward or back by an hour, a day or a year while a message waits offline: one second short of
    /// the hour on the continuous clock it is still waiting, at the hour it is held; the set clock moves neither.
    @Test(arguments: [Duration.seconds(3_600), .seconds(86_400), .seconds(31_536_000), .seconds(-3_600), .seconds(-86_400), .seconds(-31_536_000)])
    func aClockSetWhileWaitingMovesNothing(_ shift: Duration) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(600))
        harness.bound.setWall(by: shift)

        // Act
        await harness.time.advance(by: .seconds(2_999))
        try await run.settle()
        let short = try await harness.intent(submitted.intent)
        await harness.time.advance(by: .seconds(1))
        try await run.settle()
        let atTheHour = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(short.state == .pending)
        #expect(atTheHour.isHeld)
    }

    /// Ten minutes offline, then the network returns and the automatic time correction sets the wall clock two hours
    /// forward at the same moment: the message is sent once, never held.
    @Test func theTimeCorrectionWhenTheNetworkReturnsHoldsNothing() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(600))
        try await run.settle()

        // Act
        harness.bound.setWall(by: .seconds(7_200))
        try await run.online()
        let after = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(!after.isHeld)
        #expect(HeldAct.message.reached(harness, submitted) == 1)
    }

    /// An hour asleep is an hour waited: the Mac sleeps an hour with the message waiting offline, and on waking it is held.
    @Test func anHourAsleepHoldsTheMessage() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.sleepMachine(for: .seconds(3_600))
        try await run.settle()
        let after = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(after.isHeld)
    }

    /// A message the version 4 store kept with the instant of the scenario that showed the fault (21 days before this
    /// Mac's clock, a homeserver's estimate) and no wait: the upgrade holds nothing; the engine's first look gives it the
    /// wait the wall clock allows, short of the hour by five minutes, and it is held only once those have run.
    @Test func aVersionFourRowIsHeldOnlyAfterTheMarginRuns() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        try RawStore.execute(
            """
            UPDATE intent_bound SET since_ms = since_ms - 1814400000, waited_ms = NULL, boot = NULL, mono_ms = NULL, read_ms = NULL
            """, on: harness.schema.store)

        // Act
        let run = try await PathRun.start(harness)
        let atFirstLook = try await harness.intent(submitted.intent)
        await harness.time.advance(by: .seconds(299))
        try await run.settle()
        let short = try await harness.intent(submitted.intent)
        await harness.time.advance(by: .seconds(1))
        try await run.settle()
        let atTheMargin = try await harness.intent(submitted.intent)
        await run.stop()

        // Assert
        #expect(atFirstLook.state == .pending)
        #expect(short.state == .pending)
        #expect(atTheMargin.isHeld)
    }

    /// Ten minutes offline, then the Mac is shut down: started again after a day (the wall clock a day and two minutes on,
    /// the new boot two minutes old), the day counts as waited and the message is held at once; started again with the
    /// wall clock a year on, nothing of the year counts, and it is held only once it has waited the rest of its hour;
    /// started again with the wall clock a day back, the ten minutes waited stand, and it is held at the same moment, never
    /// later, so it is never sent stale.
    @Test(arguments: [RestartCase.dayOff, .clockAYearOn, .clockADayBack])
    func aRestartCarriesTheWait(_ restart: RestartCase) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let submitted = try await HeldAct.message.submit(to: harness)
        let first = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(600))
        try await first.settle()
        await first.stop()
        let later = ManualTimeSource(macStart: MacClock.reference.advanced(by: .seconds(600) + restart.wallMoved))
        harness.bound.restart(on: later.timeSource, boot: [2], up: .seconds(120))

        // Act
        let second = try await PathRun.start(harness, time: later)
        let atStart = try await harness.intent(submitted.intent)
        await later.advance(by: .seconds(3_600 - 600 - 120 - 1))
        try await second.settle()
        let short = try await harness.intent(submitted.intent)
        await later.advance(by: .seconds(1))
        try await second.settle()
        let atTheHour = try await harness.intent(submitted.intent)
        await second.stop()

        // Assert
        switch restart {
        case .dayOff:
            #expect(atStart.isHeld)
        case .clockAYearOn, .clockADayBack:
            #expect(atStart.state == .pending)
            #expect(short.state == .pending)
            #expect(atTheHour.isHeld)
        }
    }
}

/// A restart of the Mac with a message waiting.
enum RestartCase: String, Sendable, CustomTestStringConvertible {
    /// Off for a day.
    case dayOff
    /// Started again at once, the wall clock set a year forward.
    case clockAYearOn
    /// Started again at once, the wall clock set a day back.
    case clockADayBack

    /// The name in the test's arguments.
    var testDescription: String { rawValue }

    /// How far the wall clock moved from the shutdown to this boot's reading two minutes after it started.
    var wallMoved: Duration {
        switch self {
        case .dayOff: .seconds(86_400 + 120)
        case .clockAYearOn: .seconds(31_536_000 + 120)
        case .clockADayBack: .seconds(-86_400 + 120)
        }
    }
}
