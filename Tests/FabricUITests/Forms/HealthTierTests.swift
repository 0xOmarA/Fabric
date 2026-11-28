import AppKit
import FabricComponents
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSync
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// The three tiers of trouble (DESIGN.md 3.20.1 to 3.20.5): which fact is the card, the order of the footer's lines,
/// each card's kind, words, buttons and close button, and the footer's rows.
@MainActor
struct HealthTierTests {
    /// The account's wording.
    static let wording = HealthWording(server: "example.org", user: "@you:example.org")

    /// Facts with `session`, `delivery` (with every problem of `problems` beside the one it shows) and the network gone
    /// `offlineFor` ago (nil: online).
    static func facts(
        session: SessionPresentation = .active, delivery: DeliveryHealth = .healthy, problems: [DeliveryProblem]? = nil, offlineFor: Duration? = nil
    ) -> BannerFacts {
        let now = ManualTimeSource().timeSource.continuousNow
        return BannerFacts(
            session: session, delivery: delivery, connectivity: offlineFor.map { .offline(since: now - $0) } ?? .online, identity: .verified, now: now,
            problems: problems)
    }

    /// A pinned notice sent at `sent` (milliseconds).
    static func notice(
        _ event: String, type: ServerNoticeType, contact: String? = nil, limit: UsageLimitType? = nil, body: String = "Maintenance on Sunday.",
        sent: Int64 = 1_700_000_000_000, room: String = "!notices:example.org"
    ) throws -> ActiveServerNotice {
        ActiveServerNotice(
            room: try RoomId(room), event: try EventId(event), body: UserText(body), noticeType: type, adminContact: contact, limitType: limit,
            originServerTimestamp: sent)
    }

    /// Mistake: after first run was skipped the foot drew "Notifications are off for Fabric" and hid the missing
    /// recovery behind "1 more…" (C-357 A57): losing messages for good outweighs an optional permission, so an account
    /// with no recovery set up and notifications not allowed lists recovery first, and the foot's one row in a short
    /// window is recovery's.
    @Test func recoveryOutranksTheNotificationPermission() {
        // Arrange
        let now = ManualTimeSource().timeSource.continuousNow
        let facts = BannerFacts(
            session: .active, delivery: .degraded(.notificationsNotAuthorized(.denied)), connectivity: .online, identity: .verified, now: now,
            encryption: EncryptionSetup(recovery: .loaded(.notConfigured)))

        // Act
        let tiers = HealthBanner.tiers(facts)

        // Assert
        #expect(tiers.card == nil)
        #expect(tiers.lines == [HealthBanner.recoveryNotSetUp, .delivery(.notificationsNotAuthorized(.denied))])
    }

    /// The card is the highest of 3.20.4's ranking and every other card becomes a tier-2 line on top of the footer,
    /// tier-2 lines before tier-1 lines: a full disk outranks a suspension, a soft logout outranks nothing below it, a
    /// lock is neither card nor line, a closed card no longer ranks, and a soft logout's delivery problem is the same fact
    /// as its session, so it is no second line.
    @Test func healthLinesFollowTheRanking() {
        // Arrange
        let fullAndSuspended = Self.facts(session: .restricted(.suspended), delivery: .degraded(.storageUnavailable(.full)), offlineFor: .seconds(10))
        let softAndLoginItem = Self.facts(session: .softLoggedOut(.serverRequested), delivery: .degraded(.loginItemNeedsApproval), offlineFor: .seconds(10))
        let waiting = Self.facts(delivery: .degraded(.agentOutdated), offlineFor: .seconds(10))
        let locked = Self.facts(session: .restricted(.locked), delivery: .degraded(.loginItemNeedsApproval))
        let softTwice = Self.facts(session: .softLoggedOut(.serverRequested), delivery: .degraded(.sessionEnded))

        // Act
        let first = HealthBanner.tiers(fullAndSuspended)
        let second = HealthBanner.tiers(softAndLoginItem)
        let third = HealthBanner.tiers(waiting)
        let fourth = HealthBanner.tiers(locked)
        let closed = HealthBanner.tiers(fullAndSuspended, dismissed: [.storage(.unavailable(.full))])
        let fifth = HealthBanner.tiers(softTwice)

        // Assert
        #expect(first.card == .storage(.unavailable(.full)))
        #expect(first.lines == [.session(.restricted(.suspended)), .offline])
        #expect(second.card == .session(.softLoggedOut(.serverRequested)))
        #expect(second.lines == [.delivery(.loginItemNeedsApproval), .offline])
        #expect(third.card == nil)
        #expect(third.lines == [.offline, .delivery(.agentOutdated)])
        #expect(fourth.card == nil)
        #expect(fourth.lines == [.delivery(.loginItemNeedsApproval)])
        #expect(closed.card == .session(.restricted(.suspended)))
        #expect(closed.lines == [.offline])
        #expect(fifth.card == .session(.softLoggedOut(.serverRequested)) && fifth.lines.isEmpty)
    }

    /// A tier-3 fact is the card whatever tier-2 fact outranks it in PN's delivery order: a full disk, a store rollback
    /// and a resource limit each put up their card while notifications are off or the login item waits, and the tier-2
    /// fact becomes the line under it (3.20.4). The health board's one shown problem is the tier-2 one in each case.
    @Test func tierThreeCardsOutrankTierTwoProblems() {
        // Arrange
        let denied = DeliveryProblem.notificationsNotAuthorized(.denied)
        let limit = DeliveryProblem.resourceLimited(ResourceLimit(adminContact: nil, message: nil), retry: .awaitingUser)
        let full = Self.facts(delivery: .degraded(denied), problems: [.storageUnavailable(.full), denied])
        let rollback = Self.facts(delivery: .degraded(.loginItemNeedsApproval), problems: [.loginItemNeedsApproval, .storeIntegrity(.retired(.copiedFromAnotherMac))])
        let limited = Self.facts(delivery: .degraded(denied), problems: [limit, denied])

        // Act
        let fullTiers = HealthBanner.tiers(full)
        let rollbackTiers = HealthBanner.tiers(rollback)
        let limitedTiers = HealthBanner.tiers(limited)
        let fullBanner = HealthBanner.select(full)

        // Assert
        #expect(fullTiers.card == .storage(.unavailable(.full)))
        #expect(fullTiers.lines == [.delivery(denied)])
        #expect(rollbackTiers.card == .storage(.integrity(.retired(.copiedFromAnotherMac))))
        #expect(rollbackTiers.lines == [.delivery(.loginItemNeedsApproval)])
        #expect(limitedTiers.card == .delivery(limit))
        #expect(limitedTiers.lines == [.delivery(denied)])
        #expect(fullBanner == .banner(.storage(.unavailable(.full))))
    }

    /// A closed resource-limit card stays closed while a more important tier-2 fact holds beside it: the limit still
    /// holds, so no new refusal brought it back (3.20.5).
    @Test func closedResourceLimitStaysClosedUnderAHigherProblem() {
        // Arrange
        let model = HealthBannerModel(time: ManualTimeSource().timeSource)
        let denied = DeliveryProblem.notificationsNotAuthorized(.denied)
        let limit = DeliveryProblem.resourceLimited(ResourceLimit(adminContact: nil, message: nil), retry: .awaitingUser)
        let facts = Self.facts(delivery: .degraded(denied), problems: [limit, denied])

        // Act
        model.update(facts)
        let before = model.tiers.card
        model.dismiss(.delivery(limit))
        model.update(facts)
        let after = model.tiers

        // Assert
        #expect(before == .delivery(limit))
        #expect(after.card == nil)
        #expect(after.lines == [.delivery(denied)])
    }

    /// Of several announcements, the card shows the newest by `origin_server_ts`, wherever the reading lists it, and
    /// counts the others; a usage-limit notice still comes first, the newest of them when there are two (3.20.5).
    @Test func noticeCardShowsTheNewestNotice() throws {
        // Arrange
        let announcement = ServerNoticeType.unknown("m.server_notice.announcement")
        let newer = try Self.notice("$newer", type: announcement, body: "Newer", sent: 1_700_000_000_900, room: "!a:example.org")
        let older = try Self.notice("$older", type: announcement, body: "Older", sent: 1_700_000_000_100, room: "!b:example.org")
        let oldUsage = try Self.notice("$old-usage", type: .usageLimitReached, body: "Old limit", sent: 1_700_000_000_000)
        let newUsage = try Self.notice("$new-usage", type: .usageLimitReached, body: "New limit", sent: 1_700_000_000_500)

        // Act
        let news = try #require(HealthCard.notices([newer, older], wording: Self.wording, limit: nil, dismissed: []))
        let usage = try #require(HealthCard.notices([newer, newUsage, oldUsage], wording: Self.wording, limit: nil, dismissed: []))

        // Assert
        #expect(news.fact == .notice(newer.event) && news.body == "Newer")
        #expect(news.additionalNotices == "and 1 more notice")
        #expect(usage.fact == .notice(newUsage.event) && usage.body == "New limit")
        #expect(usage.additionalNotices == "and 2 more notices")
    }

    /// Each card's kind, words, buttons and close button follow 3.20.4 and 3.20.5: the suspension quotes the server; a
    /// resource limit offers Contact Administrator… only for a `mailto:` or `https:` contact, shows any other contact as
    /// text, and closes only while nothing retries; a usage-limit notice is a warning with the monthly-users sentence
    /// that never closes; an announcement is an info card that closes; "and 1 more notice" counts the rest.
    @Test func bannerKindFollowsTheFact() throws {
        // Arrange
        let mailto = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Limit reached"))
        let text = ResourceLimit(adminContact: UserText("@administrator:example.org"), message: UserText("Wait until Monday"))
        let usage = try Self.notice("$usage", type: .usageLimitReached, contact: "https://example.org/help", limit: .monthlyActiveUser)
        let announcement = try Self.notice("$news", type: .unknown("m.server_notice.announcement"))

        // Act
        let suspended = HealthCard.of(.session(.restricted(.suspended)), wording: Self.wording, reason: UserText("Spam reports"))
        let limited = HealthCard.of(.delivery(.resourceLimited(mailto, retry: .awaitingUser)), wording: Self.wording)
        let retrying = HealthCard.of(.delivery(.resourceLimited(text, retry: .syncRetrying)), wording: Self.wording)
        let usageCard = try #require(HealthCard.notices([announcement, usage], wording: Self.wording, limit: nil, dismissed: []))
        let newsCard = try #require(HealthCard.notices([announcement], wording: Self.wording, limit: nil, dismissed: []))
        let closedNews = HealthCard.notices([announcement], wording: Self.wording, limit: nil, dismissed: [announcement.event])
        let namedNotice = try Self.notice("$named", type: .usageLimitReached, contact: "@admin:example.org")
        let namedCard = try #require(HealthCard.notices([namedNotice, announcement], wording: Self.wording, limit: nil, dismissed: []))

        // Assert
        #expect(suspended.kind == .warning && suspended.dismissible && suspended.title == "Your account is suspended")
        #expect(suspended.quotes == ["example.org says: \u{201C}Spam reports\u{201D}"])
        #expect(limited.buttons == [.contactAdministrator(try #require(URL(string: "mailto:admin@example.org")))] && limited.dismissible)
        #expect(limited.title == "example.org has reached a usage limit")
        #expect(limited.administrator == nil)
        #expect(retrying.buttons.isEmpty && !retrying.dismissible && retrying.administrator == "Administrator: @administrator:example.org")
        #expect(retrying.quotes == ["example.org says: \u{201C}Wait until Monday\u{201D}"])
        #expect(usageCard.kind == .warning && !usageCard.dismissible && usageCard.fact == .notice(usage.event))
        #expect(usageCard.body == "example.org has reached its limit of monthly users. New connections are refused until an administrator raises it.")
        #expect(usageCard.buttons.map(BannerCopy.label(of:)) == ["Contact Administrator…", "Show Notice"])
        #expect(usageCard.additionalNotices == "and 1 more notice" && usageCard.administrator == nil)
        #expect(namedCard.administrator == "Administrator: @admin:example.org")
        #expect(namedCard.quotes.isEmpty && namedCard.additionalNotices == "and 1 more notice")
        #expect(namedCard.buttons.map(BannerCopy.label(of:)) == ["Show Notice"])
        #expect(newsCard.kind == .info && newsCard.dismissible && newsCard.body == "Maintenance on Sunday." && newsCard.buttons.count == 1)
        #expect(closedNews == nil)
    }

    /// An administrator contact becomes a link only for `mailto:` and `https:`.
    @Test func adminContactOpensOnlySafeSchemes() {
        // Arrange
        let contacts = ["mailto:admin@example.org", "https://example.org/support", "http://example.org", "javascript:alert(1)", "@admin:example.org", "Ask Priya"]

        // Act
        let links = contacts.map { HealthCard.safeContact($0) != nil }

        // Assert
        #expect(links == [true, true, false, false, false, false])
    }

    /// A closed card stays away while its fact holds; a closed resource limit returns when the server refuses again
    /// after the limit cleared (3.20.5), and a closed soft logout does not come back this launch.
    @Test func closedCardsStayClosedUntilTheirRule() {
        // Arrange
        let model = HealthBannerModel(time: ManualTimeSource().timeSource)
        let limit = DeliveryHealth.degraded(.resourceLimited(ResourceLimit(adminContact: nil, message: nil), retry: .awaitingUser))
        let banner = HealthBanner.delivery(.resourceLimited(ResourceLimit(adminContact: nil, message: nil), retry: .awaitingUser))

        // Act
        model.update(Self.facts(delivery: limit))
        model.dismiss(banner)
        let afterClosing = model.tiers.card
        model.update(Self.facts(delivery: .healthy))
        model.update(Self.facts(delivery: limit))
        let afterRefusal = model.tiers.card
        model.update(Self.facts(session: .softLoggedOut(.serverRequested)))
        model.dismiss(.session(.softLoggedOut(.serverRequested)))
        model.update(Self.facts())
        model.update(Self.facts(session: .softLoggedOut(.serverRequested)))
        let softAgain = model.tiers.card

        // Assert
        #expect(afterClosing == nil)
        #expect(afterRefusal == banner)
        #expect(softAgain == nil)
    }

    /// A waiting line's glyph is a spinner that spins under standard motion (C36's indicator, as the timeline's spinners
    /// do), in the footer and in the popover of every line, for the catch-up and the migration as for a waiting fact; a
    /// weather line's glyph is its symbol.
    @Test func waitingLinesSpin() {
        // Arrange
        let waiting = [HealthLine.of(.sealingKeyWaiting(.locked), wording: Self.wording), HealthLine.catchingUp(.slowLink), HealthLine.migration(fraction: 0.42)]
        let weather = HealthLine.of(.delivery(.syncStalled), wording: Self.wording)
        let options = DisplayOptionsSource.fixed(.standard)

        // Act
        let footer = HealthLinesView(actions: NoBannerActions(), options: options)
        footer.show(Array(waiting.prefix(2)))
        let popover = HealthLinesPopoverController(lines: waiting, options: options) { _ in }
        _ = popover.view
        let weatherRow = HealthLineRowView(line: weather, palette: .listPane, options: options) { _ in }

        // Assert
        #expect(footer.rows.map { ($0.glyph as? WaitingSpinner)?.isSpinning } == [true, true])
        #expect(popover.rows.map { ($0.glyph as? WaitingSpinner)?.isSpinning } == [true, true, true])
        #expect(!(weatherRow.glyph is NSProgressIndicator))
    }

    /// Under Reduce Motion a waiting line's spinner rests on its static frame, in the footer and in the popover (DESIGN.md
    /// 3.20.7: the health area's one looping animation stops); a row in a window starts spinning when Reduce Motion is
    /// turned off and rests again when it is turned back on.
    @Test func waitingSpinnerRestsUnderReduceMotion() throws {
        // Arrange
        let waiting = [HealthLine.catchingUp(.slowLink), HealthLine.migration(fraction: 0.42)]
        let options = DisplayOptionsSource.fixed(DisplayOptions(motion: .reduced))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 260, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false

        // Act
        let footer = HealthLinesView(actions: NoBannerActions(), options: options)
        footer.show(waiting)
        let popover = HealthLinesPopoverController(lines: waiting, options: options) { _ in }
        _ = popover.view
        let spinners = footer.rows.compactMap { $0.glyph as? WaitingSpinner }
        let reduced = (spinners + popover.rows.compactMap { $0.glyph as? WaitingSpinner }).map { [$0.isSpinning, $0.isDisplayedWhenStopped] }
        window.contentView?.addSubview(footer)
        options.set(.standard)
        let standard = spinners.map(\.isSpinning)
        options.set(DisplayOptions(motion: .reduced))
        let reducedAgain = spinners.map(\.isSpinning)
        footer.removeFromSuperview()

        // Assert
        #expect(spinners.count == 2)
        #expect(reduced == Array(repeating: [false, true], count: 4))
        #expect(standard == [true, true])
        #expect(reducedAgain == [false, false])
    }

    /// One and two lines draw their rows; three or more draw the first and "N more…", whose popover lists every line in
    /// rank order.
    @Test func healthLinesStackTwoThenMore() {
        // Arrange
        let lines = [
            HealthLine.of(.delivery(.loginItemNeedsApproval), wording: Self.wording), HealthLine.of(.delivery(.syncStalled), wording: Self.wording),
            HealthLine.of(.offline, wording: Self.wording), HealthLine.of(.ownershipBlocked, wording: Self.wording), HealthLine.migration(fraction: 0.5),
        ]
        let footer = HealthLinesView(actions: NoBannerActions())

        // Act
        var shapes: [[String]] = []
        for count in [1, 2, 3, 5] {
            footer.show(Array(lines.prefix(count)))
            shapes.append(footer.rows.map { $0.line?.text ?? $0.button?.title ?? "" })
        }
        let popover = HealthLinesPopoverController(lines: lines) { _ in }
        _ = popover.view

        // Assert
        #expect(shapes[0] == [lines[0].text])
        #expect(shapes[1] == [lines[0].text, lines[1].text])
        #expect(shapes[2] == [lines[0].text, "2 more…"])
        #expect(shapes[3] == [lines[0].text, "4 more…"])
        #expect(popover.rows.map(\.line) == lines)
    }

    /// The migration line's bar fills the share it reports, within 1 pt, at 0, 42 and 100 percent, from x 42 to the
    /// pane's edge less 16.
    @Test func migrationLineShowsProgress() {
        // Arrange
        let fractions = [0.0, 0.42, 1.0]

        // Act
        let bars = fractions.map { fraction -> (fill: CGFloat, track: CGFloat, text: String) in
            let row = HealthLineRowView(line: HealthLine.migration(fraction: fraction), palette: .listPane) { _ in }
            row.frame = CGRect(x: 0, y: 0, width: 260, height: row.rowHeight(forWidth: 260))
            row.layoutSubtreeIfNeeded()
            row.layout()
            return (row.barFillWidth ?? -1, row.barTrackWidth ?? -1, row.label.stringValue)
        }

        // Assert
        for (bar, fraction) in zip(bars, fractions) {
            #expect(bar.track == CGFloat(260 - 42 - 16))
            #expect(abs(bar.fill - bar.track * fraction) <= 1, "\(fraction): \(bar)")
        }
        #expect(bars.map(\.text) == ["Updating your messages… 0%", "Updating your messages… 42%", "Updating your messages… 100%"])
    }

    /// A line whose sentence and button fit stays one 28 pt row with the button 16 pt from the trailing edge; in a pane
    /// too narrow for both, the button moves under the sentence, which keeps its own start at x 42.
    @Test func lineButtonMovesUnderTheSentenceWhenNarrow() throws {
        // Arrange
        let line = HealthLine.of(.delivery(.loginItemNeedsApproval), wording: Self.wording)
        let row = HealthLineRowView(line: line, palette: .listPane) { _ in }

        // Act
        row.frame = CGRect(x: 0, y: 0, width: 600, height: row.rowHeight(forWidth: 600))
        row.layout()
        let wide = (height: row.rowHeight(forWidth: 600), button: try #require(row.button).frame, label: row.label.frame)
        row.frame = CGRect(x: 0, y: 0, width: 260, height: row.rowHeight(forWidth: 260))
        row.layout()
        let narrow = (height: row.rowHeight(forWidth: 260), button: try #require(row.button).frame, label: row.label.frame)

        // Assert
        #expect(wide.height == HealthLineRowView.height)
        #expect(wide.button.maxX == CGFloat(600 - 16))
        #expect(wide.label.minX == 42)
        #expect(narrow.height > HealthLineRowView.height)
        #expect(narrow.button.minY >= narrow.label.maxY)
        #expect(narrow.label.minX == 42 && narrow.label.maxX == CGFloat(260 - 16))
    }

    /// A line whose sentence does not fit the 260 pt pane wraps onto a second line instead of being cut ("Your server is
    /// preparing your messag…" was cut at the default window's list width, F19 of the W14.15 review), as Slack's
    /// sidebar foot lines wrap: the row grows past 28 pt, the sentence keeps x 42 to the edge less 16 and is two lines
    /// tall, and the glyph sits on its first line; in a wide pane, and for a sentence that fits, the row stays one 28 pt
    /// line. The footer is as tall as its rows and the 8 pt under them.
    @Test func longSentenceWrapsOntoASecondLine() {
        // Arrange
        let long = HealthLine.catchingUp(.serverPreparing)
        let row = HealthLineRowView(line: long, palette: .listPane) { _ in }
        let short = HealthLineRowView(line: HealthLine.of(.offline, wording: Self.wording), palette: .listPane) { _ in }
        let footer = HealthLinesView(actions: NoBannerActions())
        let oneLine = NSLayoutManager().defaultLineHeight(for: FabricFont.font(.healthLine))

        // Act
        row.frame = CGRect(x: 0, y: 0, width: 260, height: row.rowHeight(forWidth: 260))
        row.layout()
        let narrow = (height: row.rowHeight(forWidth: 260), label: row.label.frame, glyph: row.glyph.frame)
        row.frame = CGRect(x: 0, y: 0, width: 600, height: row.rowHeight(forWidth: 600))
        row.layout()
        let wide = row.rowHeight(forWidth: 600)
        footer.show([long])

        // Assert
        #expect(narrow.height > HealthLineRowView.height)
        #expect(narrow.label.minX == 42 && narrow.label.maxX == CGFloat(260 - 16))
        #expect(narrow.label.height >= 2 * oneLine - 1, "\(narrow.label)")
        #expect(narrow.label.maxY + 7 == narrow.height)
        #expect(narrow.glyph.midY < narrow.label.minY + oneLine, "\(narrow.glyph) \(narrow.label)")
        #expect(wide == HealthLineRowView.height)
        #expect(short.rowHeight(forWidth: 260) == HealthLineRowView.height)
        #expect(footer.contentHeight(forWidth: 260) == narrow.height + HealthLinesView.bottomInset)
    }

    /// An account this process has not opened yet waits with a line that says so, never one that names the Keychain.
    @Test func accountNotOpenedYetWaitsWithItsOwnLine() {
        // Arrange
        let banner = HealthBanner.openingAccount

        // Act
        let line = HealthLine.of(banner, wording: Self.wording)

        // Assert
        #expect(line == HealthLine(glyph: .waiting, text: "Opening your account…"))
        #expect(banner.tier == .waiting)
        #expect(!BannerCopy.text(of: banner).contains("Keychain"))
    }
}

/// Banner actions that do nothing.
private struct NoBannerActions: BannerActions {
    /// Does nothing.
    func perform(_ button: BannerButton) {}
}
