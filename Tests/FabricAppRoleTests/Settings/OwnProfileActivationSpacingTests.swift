@testable import FabricAppRole
import FabricCore
import FabricTestTime
import Foundation
import Testing

/// How often the app's activations read the own profile (`OwnProfileActivationSpacing`): the first activation reads,
/// one while a read is under way joins it, and after a read ends no activation reads again until 5 minutes have passed
/// on the injected clock, so a day of switching between apps sends at most one read per 5 minutes per account.
@Suite
struct OwnProfileActivationSpacingTests {
    /// The instants of a manual clock, never the Mac's.
    let start = ManualTimeSource().timeSource.continuousNow

    /// Before any read ended, an activation reads.
    @Test func activationBeforeAnyReadReads() {
        let lastEnded: ContinuousClock.Instant? = nil

        let reads = OwnProfileActivationSpacing.reads(now: start, lastEnded: lastEnded, readUnderWay: false)

        #expect(reads)
    }

    /// While a read is under way, an activation joins it, however recent the last one.
    @Test func activationDuringAReadJoinsIt() {
        let now = start + .seconds(1)

        let reads = OwnProfileActivationSpacing.reads(now: now, lastEnded: start, readUnderWay: true)

        #expect(reads)
    }

    /// An activation reads only once 5 minutes have passed since the last read ended: not a second before, and at once
    /// from then on.
    @Test func activationReadsOnlyFiveMinutesAfterTheLastRead() {
        let interval = OwnProfileActivationSpacing.interval

        let atOnce = OwnProfileActivationSpacing.reads(now: start, lastEnded: start, readUnderWay: false)
        let justBefore = OwnProfileActivationSpacing.reads(now: start + interval - .milliseconds(1), lastEnded: start, readUnderWay: false)
        let atTheInterval = OwnProfileActivationSpacing.reads(now: start + interval, lastEnded: start, readUnderWay: false)

        #expect(interval == .seconds(300))
        #expect(atOnce == false)
        #expect(justBefore == false)
        #expect(atTheInterval == true)
    }

    /// A day of activations every 30 seconds, each read taking no time: at most one read per 5 minutes, 288 in 24 hours.
    @Test func aBusyDayOfActivationsSendsOneReadPerFiveMinutes() {
        var lastEnded: ContinuousClock.Instant?
        var read = 0

        for step in 0..<(24 * 60 * 2) {
            let now = start + .seconds(30 * step)
            if OwnProfileActivationSpacing.reads(now: now, lastEnded: lastEnded, readUnderWay: false) {
                read += 1
                lastEnded = now
            }
        }

        #expect(read == 288)
    }
}
