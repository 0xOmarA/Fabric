import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricSQLite
import FabricPlatform
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The window's health banner, its fixes, PN's quit sheet and re-authentication composed in the bundle (ES 1.8.11, PN
/// 1.10.4, ES 1.4.5): the banner follows the process's health board for the shown account, its buttons open the right
/// pane, a quit with a delivery problem asks first, and Sign In Again opens the re-authentication sheet.
@MainActor
@Suite(.scratchDirectory)
struct HealthCompositionTests {
    /// A delivery problem the health board reports for the shown account puts its card in the conversation card's status
    /// slot (DESIGN.md 3.20.3). The banner's one wake serves the delivery hold and the window's opening hold, whichever is
    /// due first, so the clock follows that wake until the delivery hold has decided (at most twice: the opening hold, then
    /// the delivery hold), not once: when the opening hold was due first the banner was still held at rest (UNSTABLE
    /// 03:08 and 10:15).
    @Test func deliveryProblemOfTheShownAccountShowsItsBanner() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let shown = BannerSelection.banner(.delivery(.sessionEnded))

        // Act
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        let health = open.session.health
        await open.scene.settle { health.lastRead == .degraded(.sessionEnded) }
        for _ in 0..<2 where health.selection != shown {
            let hold = try #require(await open.scene.waitForSleeper(labelled: "health.deliveryHold"))
            await open.scene.time.advance(by: hold)
            _ = await open.scene.settleEnding { health.selection == shown }
        }
        let state = health.model.state
        let window = try #require(open.composition.window)
        let card = window.windowHealth.card.card
        let slotted = window.slots.controller(in: .statusCard)?.view
        await open.close()

        // Assert
        #expect(state == .banner(.delivery(.sessionEnded)))
        #expect(card?.fact == .health(.delivery(.sessionEnded)))
        #expect(card?.buttons == [.reauthenticate])
        #expect(slotted === window.windowHealth.card)
    }

    /// While the shown account's store was written by a newer version of Fabric (the board's `readOnly` storage
    /// problem), the open room shows the reason in place of the message box, since nothing typed could be sent; once
    /// the problem clears, the message box is back. The test reports the problem from the session source, which nothing
    /// clears by itself: the account, still starting, ends its ownership and custody checks with clears of their own
    /// sources (in the real case ownership is refused and reports the problem itself, and no start follows to clear it).
    @Test func aStoreANewerVersionWroteReplacesTheMessageBoxWithTheReason() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let window = try #require(open.composition.window)
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { window.pane.standing == .composer }

        // Act
        let health = open.session.health
        await board.report(.problem(.storageUnavailable(.readOnly(.third))), from: .session, account: open.account.key)
        await open.scene.settle { health.lastRead == .degraded(.storageUnavailable(.readOnly(.third))) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { health.tiers.card == .storage(.unavailable(.readOnly(.third))) }
        await open.scene.settle { window.pane.standingBar?.shown.line == AppCopy.newerStoreLine }
        let whileNewer = window.pane.standing
        let bannerSaw = open.session.health.storeIsNewer
        let boardHeld = await board.problems(of: open.account.key)
        let tiersShown = health.tiers
        await board.report(.clear, from: .session, account: open.account.key)
        await open.scene.settle { !Self.isDegraded(health.lastRead) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle + .seconds(5))
        await open.scene.settle { health.tiers.card == nil }
        await open.scene.settle { window.pane.standing == .composer }
        let afterwards = window.pane.standing
        await open.close()

        // Assert
        #expect(bannerSaw, "the board holds \(boardHeld); the banner's tiers \(tiersShown)")
        #expect(whileNewer == .bar(StandingBarContent(line: AppCopy.newerStoreLine, buttons: [])))
        #expect(afterwards == .composer)
    }

    /// The owner's flip-flop through the composed window (his release build, 2026-11-13): 40 times the board's catch-up
    /// turns to a slow link and back a millisecond later, at intervals from 0.13 s to 30 s as his answers came. The board
    /// flips every time; the window draws no catch-up line at any point and VoiceOver is told nothing.
    @Test func aHealthThatFlipsAndFlipsBackDrawsNothingAndAnnouncesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let key = open.account.key
        let health = open.session.health
        let window = try #require(open.composition.window)
        let line = HealthLine.catchingUp(.slowLink).text
        let intervals: [Duration] = [.milliseconds(130), .milliseconds(1_294), .seconds(30), .milliseconds(290)]
        _ = await open.scene.rest()
        let announcedBefore = open.scene.announcements.requests.count
        var flipped = 0
        var drawn: [String] = []
        var heldCatchUps = 0

        // Act
        for index in 0..<40 {
            await board.reportCatchUp(.catchingUp(.slowLink), account: key)
            flipped += await board.catchUp(of: key) == .slowLink ? 1 : 0
            _ = await open.scene.rest()
            drawn += window.windowHealth.footer.lines.map(\.text)
            heldCatchUps += health.tiers.catchingUp == .slowLink ? 1 : 0
            await open.scene.time.advance(by: .milliseconds(1))
            await board.reportCatchUp(.notCatchingUp, account: key)
            _ = await open.scene.rest()
            await open.scene.time.advance(by: intervals[index % intervals.count])
            _ = await open.scene.rest()
            drawn += window.windowHealth.footer.lines.map(\.text)
            heldCatchUps += health.tiers.catchingUp == .slowLink ? 1 : 0
        }
        let announced = Array(open.scene.announcements.requests.dropFirst(announcedBefore)).map(\.text)
        await open.close()

        // Assert
        #expect(flipped == 40)
        #expect(!drawn.contains(line))
        #expect(heldCatchUps == 0)
        #expect(announced.isEmpty)
    }

    /// The banner reads the account's delivery facts at each change of the health board and, in a loop beside it, at each
    /// change of the background-delivery agent, so two reads can be in flight at once. Forced here: a read started by an
    /// agent change while the account could not sync is held; the problem clears and the board's read of that lands;
    /// then the held read lands. The newer facts stand, so the banner goes away and stays away; with the older read kept
    /// the banner came back and said the account could not sync although it had recovered. The scene's own sync may be
    /// catching up meanwhile, which is progress and never a problem.
    @Test func anOlderReadOfTheDeliveryFactsLandingLastIsDropped() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let agent = try #require(open.composition.agentStatus)
        let key = open.account.key
        let health = open.session.health
        await board.report(.problem(.syncStalled), from: .session, account: key)
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { health.selection == .banner(.delivery(.syncStalled)) }
        let shownBefore = health.selection
        let held = HeldFirstPass()
        health.deliveryRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        agent.record(.verifying(attempt: .first))
        await open.scene.settle { held.gate.waiting == 1 }
        await board.report(.clear, from: .session, account: key)
        await open.scene.settle { held.passes >= 2 }
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.minimumShown + DeliveryNoticeHold.settle)
        await open.scene.settle { health.selection == .none }

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.settle + .seconds(1))
        _ = await open.scene.rest()
        let shown = health.selection
        let heldHealth = health.heldHealth
        let boardHealth = await board.health(of: key)
        await open.close()

        // Assert
        #expect(shownBefore == .banner(.delivery(.syncStalled)))
        #expect(!Self.isDegraded(boardHealth), "\(boardHealth)")
        #expect(shown == .none, "the banner shows \(shown) for an account that recovered")
        #expect(!Self.isDegraded(heldHealth), "the window holds \(heldHealth) for an account that recovered")
    }

    /// How a test waits before it moves the clock by the delivery hold.
    enum ClockMove: CaseIterable, Sendable {
        /// The shape the health tests had: the clock moves as soon as the fact is on the board, before the banner's own
        /// read of it landed.
        case beforeTheRead
        /// The shape they have now: the clock moves once the banner's read of the fact landed (`lastRead`).
        case afterTheRead
    }

    /// The hold starts when the banner's read of a fact lands, not when the board changed: forced here, the read of a
    /// problem is held past a move of the clock by the hold. Moved before the read landed, the clock leaves the hold
    /// unexpired at rest and the card never shows until the clock moves again (the failure the design scenes met,
    /// `.rested("the notifications tier")`); moved after it, the card shows. Either way the problem is never lost: one more
    /// move by the hold after the late read shows it.
    @Test(arguments: ClockMove.allCases)
    func theHoldStartsWhenTheBannersReadLands(_ move: ClockMove) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let key = open.account.key
        let health = open.session.health
        let expected = BannerSelection.banner(.delivery(.sessionEnded))
        await Self.letTheShownFactsAge(in: open)
        let held = HeldFirstPass()
        health.deliveryRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        await board.report(.problem(.sessionEnded), from: .session, account: key)
        await open.scene.settle { held.gate.waiting == 1 }

        // Act
        switch move {
        case .beforeTheRead:
            await open.scene.time.advance(by: DeliveryNoticeHold.settle)
            held.gate.release()
            await open.scene.settle { held.firstLanded && health.lastRead == .degraded(.sessionEnded) }
        case .afterTheRead:
            held.gate.release()
            await open.scene.settle { held.firstLanded && health.lastRead == .degraded(.sessionEnded) }
            await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        }
        _ = await open.scene.rest()
        let afterOneMove = health.selection
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { health.selection == expected }
        let afterAnother = health.selection
        await open.close()

        // Assert
        switch move {
        case .beforeTheRead: #expect(afterOneMove == .none, "\(afterOneMove)")
        case .afterTheRead: #expect(afterOneMove == expected, "\(afterOneMove)")
        }
        #expect(afterAnother == expected)
    }

    /// Lets what the banner shows when the window opens (the scene's own catch-up, while its sync request waits) stay
    /// shown longer than `DeliveryNoticeHold.minimumShown`, so new facts show after `DeliveryNoticeHold.settle` from the
    /// read that saw them, and not later because the facts shown before must stay.
    static func letTheShownFactsAge(in open: OpenWindow) async {
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.minimumShown + DeliveryNoticeHold.settle)
        _ = await open.scene.rest()
    }

    /// How the banner's two reads land.
    enum TwoReads: CaseIterable, Sendable {
        /// The older read lands first, then the newer.
        case olderFirst
        /// The newer read lands first, then the older.
        case newerFirst
        /// The newer read is never held and lands while the older one still is; the older lands last.
        case newerWhileOlderHeld
    }

    /// The banner never misses a line, whatever order its reads land in: a read started by an agent change while the
    /// account is healthy, and a read started while that one is held by the account's session ending. In every order the
    /// session's end is shown once it has held from the read that saw it; the older read, healthy, never takes its
    /// place.
    @Test(arguments: TwoReads.allCases)
    func theNewestReadStandsInEveryOrderTheReadsLand(_ order: TwoReads) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let agent = try #require(open.composition.agentStatus)
        let key = open.account.key
        let health = open.session.health
        let expected = BannerSelection.banner(.delivery(.sessionEnded))
        await Self.letTheShownFactsAge(in: open)
        let reads = HeldReads(holding: order == .newerWhileOlderHeld ? 1 : 2)
        health.deliveryRead = { await reads.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        agent.record(.verifying(attempt: .first))
        await open.scene.settle { reads.gates[0].waiting == 1 }
        await board.report(.problem(.sessionEnded), from: .session, account: key)
        await open.scene.settle { reads.started >= 2 }

        // Act
        switch order {
        case .olderFirst:
            reads.gates[0].release()
            await open.scene.settle { reads.landed.contains(0) }
            reads.gates[1].release()
        case .newerFirst:
            reads.gates[1].release()
            await open.scene.settle { reads.landed.contains(1) }
            reads.gates[0].release()
        case .newerWhileOlderHeld:
            await open.scene.settle { reads.landed.contains(1) }
            reads.gates[0].release()
        }
        await open.scene.settle { reads.landed.contains(0) && reads.landed.contains(1) }
        let read = health.lastRead
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        _ = await open.scene.rest()
        let shown = health.selection
        await open.close()

        // Assert
        #expect(read == .degraded(.sessionEnded), "the banner kept the older read: \(read)")
        #expect(shown == expected, "\(shown)")
    }

    /// Whether `health` is a problem, not health or progress.
    private static func isDegraded(_ health: DeliveryHealth) -> Bool {
        if case .degraded = health { true } else { false }
    }

    /// A delivery problem that comes and goes within a millisecond, 20 times, shows no card and tells VoiceOver nothing:
    /// a card announces itself when it shows (DESIGN.md 3.20.7), so a card that flashed would be said each time.
    @Test func aProblemThatFlipsAndFlipsBackShowsNoCardAndAnnouncesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let key = open.account.key
        let window = try #require(open.composition.window)
        open.scene.screenReader.state = .running
        _ = await open.scene.rest()
        let announcedBefore = open.scene.announcements.requests.count
        var cards: [HealthCard] = []

        // Act
        for _ in 0..<20 {
            await board.report(.problem(.sessionEnded), from: .session, account: key)
            _ = await open.scene.rest()
            cards += [window.windowHealth.card.card].compactMap { $0 }
            await open.scene.time.advance(by: .milliseconds(1))
            await board.report(.clear, from: .session, account: key)
            _ = await open.scene.rest()
            await open.scene.time.advance(by: .seconds(3))
            _ = await open.scene.rest()
            cards += [window.windowHealth.card.card].compactMap { $0 }
        }
        let announced = Array(open.scene.announcements.requests.dropFirst(announcedBefore)).map(\.text)
        await open.close()

        // Assert
        #expect(cards.isEmpty)
        #expect(announced.isEmpty)
    }

    /// Settings › Notifications says the delivery health the window holds, not the board's latest reading (DESIGN.md
    /// 3.20.1): the session's problem coming and going within a millisecond, 20 times, never changes the pane's
    /// sentence and makes it read its facts not once while it comes and goes (reads between the flips are the account's
    /// own work as the clock moves); the same problem held changes the sentence once it has held 2 s.
    @Test func theNotificationsPaneSaysOnlyAHealthThatHolds() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let key = open.account.key
        let settings = open.session.settings
        await open.scene.settled { settings.startNotifications() }
        await open.scene.settle { if case .ready = settings.notifications { true } else { false } }
        guard case .ready(let pane) = settings.notifications else {
            Issue.record("the notifications pane did not load: \(settings.notifications)")
            await open.close()
            return
        }
        _ = await open.scene.rest()
        let sentenceBefore = pane.state.snapshot.effective
        var said: [EffectiveNotificationState] = []
        var readsInFlips = 0

        // Act
        for _ in 0..<20 {
            let readsBefore = settings.statistics.notificationReads
            await board.report(.problem(.sessionEnded), from: .session, account: key)
            _ = await open.scene.rest()
            said.append(pane.state.snapshot.effective)
            await open.scene.time.advance(by: .milliseconds(1))
            await board.report(.clear, from: .session, account: key)
            _ = await open.scene.rest()
            readsInFlips += settings.statistics.notificationReads - readsBefore
            await open.scene.time.advance(by: .seconds(3))
            _ = await open.scene.rest()
            said.append(pane.state.snapshot.effective)
        }
        await board.report(.problem(.sessionEnded), from: .session, account: key)
        await open.scene.settle { open.session.health.lastRead == .degraded(.sessionEnded) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { pane.state.snapshot.effective == .degraded(.sessionEnded) }
        let held = pane.state.snapshot.effective
        await open.close()

        // Assert
        #expect(sentenceBefore != .degraded(.sessionEnded))
        #expect(said.count == 40 && said.allSatisfy { $0 == sentenceBefore })
        #expect(readsInFlips == 0)
        #expect(held == .degraded(.sessionEnded))
    }

    /// The notifications pane stops following its facts when its account leaves (`stopFollowing()`): its follow ends,
    /// and a problem that holds and changes the window's health afterwards makes the pane read nothing and say nothing new.
    @Test func theNotificationsPaneStopsFollowingWhenItsAccountLeaves() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let settings = open.session.settings
        await open.scene.settled { settings.startNotifications() }
        await open.scene.settle { if case .ready = settings.notifications { true } else { false } }
        guard case .ready(let pane) = settings.notifications else {
            Issue.record("the notifications pane did not load: \(settings.notifications)")
            await open.close()
            return
        }
        _ = await open.scene.rest()
        let following = settings.runningFollowers

        // Act
        settings.stopFollowing()
        _ = await open.scene.rest()
        let reads = settings.statistics.notificationReads
        let sentence = pane.state.snapshot.effective
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        _ = await open.scene.rest()
        let windowChanged = open.session.health.heldHealth != .healthy
        let after = (followers: settings.runningFollowers, reads: settings.statistics.notificationReads, sentence: pane.state.snapshot.effective)
        await open.close()

        // Assert
        #expect(following > 0)
        #expect(windowChanged)
        #expect(after.followers == 0)
        #expect(after.reads == reads && after.sentence == sentence)
    }

    /// The banner's model waits out the offline grace itself (the offline line after 3 s, C36); an account that leaves
    /// within that wait ends it with its banner, so no follower is left for it and the grace's end changes nothing.
    @Test func anOfflineGraceWaitEndsWhenTheBannerStops() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await OpenWindow.launch(rooms: 1, systemEvents: events)
        let health = open.session.health
        _ = await open.scene.rest()
        events.goOffline()
        await open.scene.settle { health.isOffline }
        let before = (selection: health.selection, tiers: health.tiers)

        // Act
        health.stop()
        _ = await open.scene.rest()
        let running = health.runningTasks
        await open.scene.time.advance(by: .seconds(3))
        _ = await open.scene.rest()
        let after = (selection: health.selection, tiers: health.tiers, running: health.runningTasks)
        await open.close()

        // Assert
        #expect(running == 0)
        #expect(after.running == 0)
        #expect(after.selection == before.selection && after.tiers == before.tiers)
    }

    /// A delivery reading still in flight when the account's banner stops (the account left) changes nothing once it
    /// finishes: no hold wake starts and no other follower runs, and moving the clock past the hold shows nothing for the
    /// account. A listener's reading outlives its cancellation, and before this rule it handed the gone account's facts
    /// to the banner and started the hold's 2 s wake again.
    @Test func aReadingThatFinishesAfterTheBannerStoppedChangesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let health = open.session.health
        _ = await open.scene.rest()
        let held = HeldFirstPass()
        health.deliveryRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        await open.scene.settle { held.gate.waiting == 1 }
        let before = (selection: health.selection, tiers: health.tiers, held: health.heldHealth)

        // Act
        health.stop()
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let running = health.runningTasks
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        _ = await open.scene.rest()
        let after = (selection: health.selection, tiers: health.tiers, held: health.heldHealth)
        await open.close()

        // Assert
        #expect(running == 0)
        #expect(after.selection == before.selection && after.tiers == before.tiers && after.held == before.held, "\(before) → \(after)")
        #expect(after.selection != .banner(.delivery(.sessionEnded)))
    }

    /// A catch-up that holds shows its line once it has held 2 s, and stays 5 s from then though it clears half a second
    /// later: not at 0.5 s, shown at 2 s, still shown at 5 s, gone at 7 s.
    @Test func aCatchUpThatHoldsShowsItsLineAfterTwoSecondsAndKeepsItFive() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let key = open.account.key
        let window = try #require(open.composition.window)
        let line = HealthLine.catchingUp(.slowLink).text
        let shows = { window.windowHealth.footer.lines.map(\.text).contains(line) }
        _ = await open.scene.rest()

        // Act
        await board.reportCatchUp(.catchingUp(.slowLink), account: key)
        await open.scene.time.advance(by: .milliseconds(500))
        _ = await open.scene.rest()
        let atHalf = shows()
        await open.scene.time.advance(by: .milliseconds(1_500))
        _ = await open.scene.rest()
        let atTwo = shows()
        await open.scene.time.advance(by: .milliseconds(500))
        await board.reportCatchUp(.notCatchingUp, account: key)
        await open.scene.time.advance(by: .milliseconds(2_500))
        _ = await open.scene.rest()
        let atFive = shows()
        await open.scene.time.advance(by: .seconds(2))
        _ = await open.scene.rest()
        let atSeven = shows()
        await open.close()

        // Assert
        #expect([atHalf, atTwo, atFive, atSeven] == [false, true, true, false])
    }

    /// A full disk reported while the login item waits for approval (the board's shown problem, which outranks it in
    /// PN's order) puts the storage card in the status slot with the login item as the line under it (DESIGN.md 3.20.4):
    /// the window reads every problem of the account and hears of one its published health hides.
    @Test func fullDiskUnderAHigherProblemShowsTheStorageCard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        let key = open.account.key
        let health = open.session.health
        await Self.letTheShownFactsAge(in: open)
        await board.report(.problem(.loginItemNeedsApproval), from: .session, account: key)
        await open.scene.settle { health.lastRead == .degraded(.loginItemNeedsApproval) }
        await open.scene.time.advance(by: DeliveryNoticeHold.settle)
        await open.scene.settle { health.tiers.lines.contains(.delivery(.loginItemNeedsApproval)) }

        // Act
        await board.report(.problem(.storageUnavailable(.full)), from: .ownership, account: key)
        _ = await open.scene.rest()
        await open.scene.time.advance(by: DeliveryNoticeHold.minimumShown)
        await open.scene.settle { health.tiers.card == .storage(.unavailable(.full)) }
        let tiers = health.tiers
        let window = try #require(open.composition.window)
        let card = window.windowHealth.card.card
        let lines = window.windowHealth.footer.lines.map(\.text)
        await open.close()

        // Assert
        #expect(tiers.card == .storage(.unavailable(.full)))
        #expect(tiers.lines.contains(.delivery(.loginItemNeedsApproval)))
        #expect(card?.fact == .health(.storage(.unavailable(.full))))
        #expect(lines.contains(HealthLine.of(.delivery(.loginItemNeedsApproval), wording: HealthWording(user: open.account.userId)).text))
    }

    /// The agent's registration problem counts as a delivery problem only while background delivery is on.
    @Test func agentThatNeedsApprovalIsADeliveryProblemOnlyWhileBackgroundDeliveryIsOn() {
        // Arrange
        let agent = AgentStatusReading.state(.needsApproval)

        // Act
        let on = AccountHealthBanner.delivery(.healthy, agent: agent, preference: .on)
        let off = AccountHealthBanner.delivery(.healthy, agent: agent, preference: .off)
        let skipped = AccountHealthBanner.delivery(.healthy, agent: .skipped, preference: .on)

        // Assert
        #expect(on == .degraded(.loginItemNeedsApproval))
        #expect(off == .healthy)
        #expect(skipped == .healthy)
    }

    /// While the registrar puts this build's background item in place of another build's (`updating`, PN 1.4), the
    /// window's delivery fact is `agentOutdated`, whose banner says "Fabric is updating its background item." and waits;
    /// once the wait ends without this build's agent, it is `agentNotRunning`, whose banner says so and opens the
    /// notification settings.
    @Test func anUpdatingBackgroundItemIsSaidUntilItRunsOrTheWaitEnds() {
        // Arrange
        let waiting = AgentStatusReading.state(.updating)
        let gaveUp = AgentStatusReading.state(.notRunning(.noLiveAgent))

        // Act
        let updating = AccountHealthBanner.delivery(.healthy, agent: waiting, preference: .on)
        let updatingProblems = AccountHealthBanner.problems([], agent: waiting, preference: .on)
        let ended = AccountHealthBanner.delivery(.healthy, agent: gaveUp, preference: .on)

        // Assert
        #expect(updating == .degraded(.agentOutdated))
        #expect(updatingProblems == [.agentOutdated])
        #expect(BannerCopy.delivery(.agentOutdated) == "Fabric is updating its background item.")
        #expect(HealthBanner.delivery(.agentOutdated).action == .none)
        #expect(ended == .degraded(.agentNotRunning(.noLiveAgent)))
        #expect(HealthBanner.delivery(.agentNotRunning(.noLiveAgent)).action == .openSettings(.notifications))
    }

    /// Corpus row 19 "disk full" through the production composition (PN-S42, backbone 5.2 `diskFull`: pause, visible,
    /// retried): the disk fills (the test VFS's `fullUntilReleased` over the account's store folder) while the owner's
    /// sync brings Alice's messages, so the segment's commit fails, and the shown account's banner turns the storage
    /// banner. Keep the disk full until the engine polls from the same position after its first backoff, since a
    /// storage report alone can also come from the bootstrap writer. Once space comes back, the server offers the same
    /// batch on every retry until the stream advances. The storage banner stays for the minimum shown time.
    @Test func fullDiskWhileSyncingSelectsTheStorageBannerUntilASegmentCommits() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        scene.server.setLongPolls(.parkUntilAnswered)
        let account = try await scene.signIn()
        let room = "!disk:fabric.test"
        let world = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: room, messages: ["before"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") }
        _ = await scene.rest()
        let health = try #require(composition.window?.session?.health)
        let full = BannerSelection.banner(.storage(.unavailable(.full)))
        let batch = try AppScene.syncResponse(next: "s2", room: room, messages: ["during"], joining: false)

        // Act
        let board = try #require(composition.process?.environment.board)
        world.fillDisk()
        #expect(scene.answerSync(from: "s1", with: batch))
        await scene.settle(untilAsync: { await board.accountProblem(of: account.key) == .storageUnavailable(.full) })
        let fetchesWhileFull = scene.syncRequests(from: "s1")
        await scene.time.advance(by: .seconds(2))
        await scene.settle { scene.syncParked(from: "s1") }
        await scene.settle { health.lastRead == .degraded(.storageUnavailable(.full)) }
        await scene.time.advance(by: DeliveryNoticeHold.settle)
        await scene.settle { health.selection == full }
        let whileFull = health.selection
        world.releaseFull()
        scene.server.addRoute(MemoryRoute("disk.recover", serving: .sync) { request, _ in
            request.queryValue("since") == "s1" ? .answer(.response(batch)) : .pass
        })
        _ = scene.answerSync(from: "s1", with: batch)
        await scene.settle(untilAsync: {
            let problem = await board.accountProblem(of: account.key)
            return problem == nil && scene.syncParked(from: "s2")
        })
        await scene.settle { health.lastRead != .degraded(.storageUnavailable(.full)) }
        let stillShown = health.selection
        await scene.time.advance(by: DeliveryNoticeHold.minimumShown)
        await scene.settle { health.selection != full }
        let afterCommit = health.selection
        let resumedFrom = scene.syncParked(from: "s2")
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(whileFull == full)
        #expect(fetchesWhileFull == 1)
        #expect(stillShown == full)
        #expect(afterCommit == .none)
        #expect(resumedFrom)
        #expect(end == .quit)
    }

    /// The banners' fixes: Fabric's page in System Settings › Notifications through the opener, a Settings pane in the
    /// Settings window.
    @Test func bannerButtonsOpenTheNotificationPageAndTheSettingsPane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let actions = try #require(open.composition.bannerActions)

        // Act
        actions.perform(.openNotificationPermissionSettings)
        actions.perform(.showSettings(.storage))
        let opened = open.scene.systemSettings.opened
        let pane = open.window.settingsModel.pane
        await open.close()

        // Assert
        #expect(opened == [.notifications(bundleIdentifier: BuildIdentity.bundleIdentifier)])
        #expect(pane == .storage)
        #expect(open.window.settings != nil)
    }

    /// Quitting while an account's notifications arrive only while Fabric is open (its background item needs approval)
    /// shows the quit sheet; Fix keeps the app running and opens the fix, Quit Anyway quits.
    @Test func quitWithADeliveryProblemAsksAndFixKeepsTheAppRunning() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try #require(open.composition.agentStatus).record(.needsApproval)
        let actions = try #require(open.composition.bannerActions)

        // Act
        let fixing = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { open.window.quitSheet != nil }
        open.window.quitSheet?.fix()
        let fixed = await open.scene.result(of: fixing)
        let quitting = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { open.window.quitSheet != nil }
        open.window.quitSheet?.quitAnyway()
        let quit = await open.scene.result(of: quitting)
        let performed = actions.performed
        let sheets = open.window.statistics.quitSheets
        await open.close()

        // Assert
        #expect(fixed == .stay)
        #expect(performed == [.openLoginItems])
        #expect(quit == .quit)
        #expect(sheets == 2)
    }

    /// Quitting asks nothing when it makes nothing worse that the user could fix: an account whose notifications do not
    /// arrive while Fabric is open either (its session ended; no permission to notify reads the same way), and an agent
    /// the registrar is still checking, which may well be running and is not yet known not to.
    @Test func quitThatMakesNothingWorseAsksNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let board = try #require(open.composition.process?.environment.board)
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        let agent = try #require(open.composition.agentStatus)

        // Act
        let sessionEnded = await open.scene.settled { await open.composition.confirmQuit() }
        await board.report(.clear, from: .session, account: open.account.key)
        agent.record(.verifying(attempt: .first))
        let whileChecking = await open.scene.settled { await open.composition.confirmQuit() }
        agent.record(.notRunning(.noLiveAgent))
        let notRunning = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { open.window.quitSheet != nil }
        open.window.quitSheet?.cancel()
        let found = await open.scene.result(of: notRunning)
        let sheets = open.window.statistics.quitSheets
        await open.close()

        // Assert
        #expect(sessionEnded == .quit)
        #expect(whileChecking == .quit)
        #expect(found == .stay)
        #expect(sheets == 1)
    }

    /// The end of the session (log out, restart, shut down) quits without asking even when quitting would stop an
    /// account's notifications: nobody could answer in time, and a sheet would hold the session's end up. A request to
    /// quit Fabric asks as before.
    @Test func theEndOfTheSessionQuitsWithoutAsking() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try #require(open.composition.agentStatus).record(.needsApproval)

        // Act
        let sessionEnds = await open.scene.settled { await open.composition.confirmQuit(.sessionEnds) }
        let sheetsAtTheSessionsEnd = open.window.statistics.quitSheets
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit(.quitFabric) }
        await open.scene.settle { open.window.quitSheet != nil }
        open.window.quitSheet?.cancel()
        let asked = await open.scene.result(of: asking)
        await open.close()

        // Assert
        #expect(sessionEnds == .quit)
        #expect(sheetsAtTheSessionsEnd == 0)
        #expect(asked == .stay)
    }

    /// A request to quit Fabric that reached the agent (a script's or the Dock's `quit`: both roles share the bundle
    /// identifier) arrives as `quitRequested`: the app asks AppKit to quit, as its Quit menu item does.
    @Test func aQuitPassedOnByTheAgentQuitsTheApp() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let signals = try #require(open.composition.process?.signals)

        // Act
        signals.post(.quitRequested)
        await open.scene.settle { open.scene.activations.quitRequests == 1 }
        let requests = open.scene.activations.quitRequests
        await open.close()

        // Assert
        #expect(requests == 1)
    }

    /// Quit with the conversation's Details sheet and a person's profile card open gets the same result as Quit with
    /// nothing open (row B19's 60 s of nothing): both are taken down before the question, the question shows, and its
    /// answer decides. AppKit queues a sheet begun while another shows, so a question begun behind Details waited
    /// unseen; the account's scope keeps windows of its own and stays live.
    @Test func quitWithTheDetailsSheetOpenAsksInFrontOfIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        try await open.showRoomWithRows(try RoomId("!room0:fabric.test"))
        let session = try #require(window.session)
        window.openConversationDetails()
        await open.scene.settle { window.details.form == .sheet }
        window.showProfileCard(of: AppScene.alice, in: session, at: CGPoint(x: 10, y: 10))
        await open.scene.settle { window.details.card != nil }
        try #require(open.composition.agentStatus).record(.needsApproval)
        let before = Set(session.ui.presented)

        // Act
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { window.quitSheet != nil }
        let during = (window.details.form, window.details.card == nil, session.ui.presented, session.ui.isLive)
        window.quitSheet?.quitAnyway()
        let decision = await open.scene.result(of: asking)
        await open.close()

        // Assert
        #expect(before.isSuperset(of: [.detailsSheet, .profileCard]))
        #expect(during.0 == DetailsForm.none)
        #expect(during.1)
        #expect(
            Set(during.2)
                == before.subtracting([.detailsSheet, .form, .question, .message, .menu, .profileCard, .composerSuggestions]).union([.quitQuestion]))
        #expect(during.3)
        #expect(decision == .quit)
    }

    /// Before AppKit terminates (`FabricApplication.terminate(_:)`, which refuses while a sheet is attached), the
    /// composition takes down the conversation's Details sheet and a profile card, which lose nothing; the account's scope
    /// stays live. While the notification quit question shows, the composition says so, so a second Quit brings the
    /// question forward instead of taking anything down.
    @Test func aQuitTakesDownWhatLosesNothingAndLeavesTheQuitQuestionInFront() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        try await open.showRoomWithRows(try RoomId("!room0:fabric.test"))
        let session = try #require(window.session)
        window.openConversationDetails()
        await open.scene.settle { window.details.form == .sheet }
        window.showProfileCard(of: AppScene.alice, in: session, at: CGPoint(x: 10, y: 10))
        await open.scene.settle { window.details.card != nil }
        try #require(open.composition.agentStatus).record(.needsApproval)

        // Act
        let questionBefore = open.composition.bringQuitQuestionForward()
        open.composition.takeDownForQuit(everything: false)
        let afterTakingDown = (window.details.form, window.details.card == nil, session.ui.isLive)
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { window.quitSheet != nil }
        let questionDuring = open.composition.bringQuitQuestionForward()
        window.quitSheet?.cancel()
        let decision = await open.scene.result(of: asking)
        await open.close()

        // Assert
        #expect(!questionBefore)
        #expect(afterTakingDown.0 == DetailsForm.none)
        #expect(afterTakingDown.1)
        #expect(afterTakingDown.2)
        #expect(questionDuring)
        #expect(decision == .stay)
    }

    /// Quit over a sheet that holds work asks once, in the app's confirm dialog over that sheet: "Quit Fabric?", what is
    /// lost in the form's own words for New Room, the general sentence naming a sheet the window does not know, and Quit
    /// destructive, so only a click quits. Quit answers quit and Cancel answers stay.
    @Test func quitOverASheetAsksInTheSheetsOwnWords() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        await open.scene.settled { window.perform(.newRoom) }
        let form = try #require(window.form?.window)
        let unknown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        unknown.title = "Add Contact"
        var answers: [Bool] = []

        // Act
        open.scene.prompts.confirmation = .confirmed
        open.composition.askToQuit(over: form) { answers.append($0) }
        open.scene.prompts.confirmation = .cancelled
        open.composition.askToQuit(over: unknown) { answers.append($0) }
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(
            asked == [
                FabricAppRole.Confirmation(
                    message: "Quit Fabric?", detail: "The room you were setting up has not been created. If you quit, it is lost.",
                    confirmTitle: "Quit", destructive: true),
                FabricAppRole.Confirmation(
                    message: "Quit Fabric?", detail: "\u{201C}Add Contact\u{201D} is still open. If you quit, what you entered there is lost.",
                    confirmTitle: "Quit", destructive: true),
            ])
        #expect(answers == [true, false])
    }

    /// With every account's notifications on, quitting asks nothing.
    @Test func quitWithHealthyNotificationsAsksNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        let decision = await open.scene.settled { await open.composition.confirmQuit() }
        await open.close()

        // Assert
        #expect(decision == .quit)
        #expect(open.window.statistics.quitSheets == 0)
    }

    /// Sign In Again on a soft-logged-out account opens the re-authentication sheet with the homeserver's methods.
    @Test func signInAgainOpensTheReauthenticationSheetOfASoftLoggedOutAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"no"}"#)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await open.scene.settled(throwing: { try await registry.account(open.account.key) }) else {
            Issue.record("the account has no registry row")
            return
        }
        _ = try await open.scene.settled(throwing: {
            try await registry.transition(open.account.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        })
        let actions = try #require(open.composition.bannerActions)

        // Act
        actions.perform(.reauthenticate)
        await open.commandsSettled()
        let kind = open.window.form?.kind
        let informations = open.scene.prompts.informations
        await open.close()

        // Assert
        guard case .reauthentication(let model) = kind else {
            Issue.record("the re-authentication sheet was not shown: \(informations.joined(separator: " | "))")
            return
        }
        #expect(model.options.password)
        #expect(open.window.statistics.reauthenticationSheets == 1)
    }
}

/// The banner's reads as a test holds them: the first `holding` passes each wait at their own gate, every later one goes
/// through; the passes that went through are counted by number.
@MainActor
private final class HeldReads {
    /// One gate per held pass, in the order the passes started.
    let gates: [HeldGate]
    /// How many passes started.
    private(set) var started = 0
    /// The numbers of the passes that went through, the first being 0.
    private(set) var landed: Set<Int> = []

    /// Holds the first `holding` passes.
    init(holding: Int) {
        gates = (0..<holding).map { _ in HeldGate() }
    }

    /// Waits at this pass's gate, if it has one.
    func pass() async {
        let number = started
        started += 1
        if gates.indices.contains(number) {
            await gates[number].pass()
        }
        landed.insert(number)
    }
}
