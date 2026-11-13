import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestTime
import Testing

/// The window's delivery notices show held facts only (DESIGN.md 3.20.1; the owner's release build, 2026-11-13, whose
/// "Catching up on a slow connection" line appeared for a frame and went, again and again): new facts show once they
/// have held 2 s, shown facts stay at least 5 s, and facts that come and go sooner never show.
struct DeliveryNoticeHoldTests {
    /// Catching up on a slow link.
    static let catchingUp = DeliveryNoticeFacts(health: .catchingUp(.slowLink), delivery: .catchingUp(.slowLink), problems: [], catchingUp: .slowLink)
    /// Sync stalled.
    static let stalled = DeliveryNoticeFacts(health: .degraded(.syncStalled), delivery: .degraded(.syncStalled), problems: [.syncStalled], catchingUp: nil)

    /// The owner's flip-flop: 428 times the health turns to catching up and back 1 ms later, at intervals from 0.13 s
    /// to 30 s as his answers came; with the hold woken at every instant it names, nothing is ever shown.
    @Test func aFlipFlopLikeTheOwnersShowsNothing() {
        // Arrange
        var hold = DeliveryNoticeHold()
        var now = ManualTimeSource().timeSource.continuousNow
        let intervals: [Duration] = [.milliseconds(130), .milliseconds(290), .milliseconds(1_294), .milliseconds(5_712), .seconds(30)]
        var shown: [DeliveryNoticeFacts] = []

        // Act
        for index in 0..<428 {
            var due = hold.read(Self.catchingUp, at: now)
            shown.append(hold.shown)
            now += .milliseconds(1)
            if let wake = due, wake <= now {
                due = hold.decide(at: wake)
                shown.append(hold.shown)
            }
            due = hold.read(.quiet, at: now)
            shown.append(hold.shown)
            let next = now + intervals[index % intervals.count]
            if let wake = due, wake <= next {
                _ = hold.decide(at: wake)
                shown.append(hold.shown)
            }
            now = next
        }

        // Assert
        #expect(shown.count >= 856)
        #expect(shown.allSatisfy { $0 == .quiet })
    }

    /// Facts that hold show at 2 s, not before; cleared half a second later, they stay until 5 s after they showed,
    /// and the hold names each instant it must be asked again.
    @Test func heldFactsShowAfterTwoSecondsAndStayFive() {
        // Arrange
        var hold = DeliveryNoticeHold()
        let start = ManualTimeSource().timeSource.continuousNow

        // Act
        let first = hold.read(Self.catchingUp, at: start)
        let early = hold.decide(at: start + .seconds(2) - .milliseconds(1))
        let notYet = hold.shown
        let settled = hold.decide(at: start + .seconds(2))
        let shownAtTwo = hold.shown
        let clearing = hold.read(.quiet, at: start + .milliseconds(2_500))
        let beforeFive = hold.decide(at: start + .seconds(7) - .milliseconds(1))
        let stillShown = hold.shown
        let cleared = hold.decide(at: start + .seconds(7))
        let gone = hold.shown

        // Assert
        #expect(DeliveryNoticeHold.settle == .seconds(2))
        #expect(DeliveryNoticeHold.minimumShown == .seconds(5))
        #expect([first, early, settled] == [start + .seconds(2), start + .seconds(2), nil])
        #expect([notYet, shownAtTwo] == [.quiet, Self.catchingUp])
        #expect([clearing, beforeFive, cleared] == [start + .seconds(7), start + .seconds(7), nil])
        #expect([stillShown, gone] == [Self.catchingUp, .quiet])
    }

    /// Facts that change before they have held restart the wait: a stall read at 0 and catching up read at 1 s show
    /// nothing at 2.5 s and the catch-up at 3 s; the stall never shows.
    @Test func factsThatChangeBeforeTheyHoldRestartTheWait() {
        // Arrange
        var hold = DeliveryNoticeHold()
        let start = ManualTimeSource().timeSource.continuousNow

        // Act
        _ = hold.read(Self.stalled, at: start)
        let restarted = hold.read(Self.catchingUp, at: start + .seconds(1))
        _ = hold.decide(at: start + .milliseconds(2_500))
        let meanwhile = hold.shown
        _ = hold.decide(at: start + .seconds(3))
        let then = hold.shown

        // Assert
        #expect(restarted == start + .seconds(3))
        #expect([meanwhile, then] == [.quiet, Self.catchingUp])
    }
}
