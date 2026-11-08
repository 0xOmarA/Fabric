import AppKit
import FabricAPI
import FabricCore
import FabricE2EE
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

    /// Facts with `session`, `delivery` and the network gone `offlineFor` ago (nil: online).
    static func facts(session: SessionPresentation = .active, delivery: DeliveryHealth = .healthy, offlineFor: Duration? = nil) -> BannerFacts {
        let now = ManualTimeSource().timeSource.continuousNow
        return BannerFacts(
            session: session, delivery: delivery, connectivity: offlineFor.map { .offline(since: now - $0) } ?? .online, identity: .verified, now: now)
    }

    /// A pinned notice.
    static func notice(_ event: String, type: ServerNoticeType, contact: String? = nil, limit: UsageLimitType? = nil, body: String = "Maintenance on Sunday.")
        throws -> ActiveServerNotice
    {
        ActiveServerNotice(
            room: try RoomId("!notices:example.org"), event: try EventId(event), body: UserText(body), noticeType: type, adminContact: contact,
            limitType: limit)
    }

    /// The card is the highest of 3.20.4's ranking and every other card becomes a tier-2 line on top of the footer,
    /// tier-2 lines before tier-1 lines: a full disk outranks a suspension, a soft logout outranks nothing below it, a
    /// lock is neither card nor line, a closed card no longer ranks, and a soft logout's delivery problem is the same fact
    /// as its session, so it is no second line.
    @Test func healthLinesFollowTheRanking() {
        // Arrange
        let fullAndSuspended = Self.facts(session: .restricted(.suspended), delivery: .degraded(.storageUnavailable(.full)), offlineFor: .seconds(10))
        let softAndLoginItem = Self.facts(session: .softLoggedOut, delivery: .degraded(.loginItemNeedsApproval), offlineFor: .seconds(10))
        let waiting = Self.facts(delivery: .degraded(.agentOutdated), offlineFor: .seconds(10))
        let locked = Self.facts(session: .restricted(.locked), delivery: .degraded(.loginItemNeedsApproval))
        let softTwice = Self.facts(session: .softLoggedOut, delivery: .degraded(.sessionEnded))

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
        #expect(second.card == .session(.softLoggedOut))
        #expect(second.lines == [.delivery(.loginItemNeedsApproval), .offline])
        #expect(third.card == nil)
        #expect(third.lines == [.offline, .delivery(.agentOutdated)])
        #expect(fourth.card == nil)
        #expect(fourth.lines == [.delivery(.loginItemNeedsApproval)])
        #expect(closed.card == .session(.restricted(.suspended)))
        #expect(closed.lines == [.offline])
        #expect(fifth.card == .session(.softLoggedOut) && fifth.lines.isEmpty)
    }

    /// Each card's kind, words, buttons and close button follow 3.20.4 and 3.20.5: the suspension quotes the server; a
    /// resource limit offers Contact Administrator… only for a `mailto:` or `https:` contact, shows any other contact as
    /// text, and closes only while nothing retries; a usage-limit notice is a warning with the monthly-users sentence
    /// that never closes; an announcement is an info card that closes; "and 1 more notice" counts the rest.
    @Test func bannerKindFollowsTheFact() throws {
        // Arrange
        let mailto = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Limit reached"))
        let text = ResourceLimit(adminContact: UserText("Priya in #ops"), message: nil)
        let usage = try Self.notice("$usage", type: .usageLimitReached, contact: "https://example.org/help", limit: .monthlyActiveUser)
        let announcement = try Self.notice("$news", type: .unknown("m.server_notice.announcement"))

        // Act
        let suspended = HealthCard.of(.session(.restricted(.suspended)), wording: Self.wording, reason: UserText("Spam reports"))
        let limited = HealthCard.of(.delivery(.resourceLimited(mailto, retry: .awaitingUser)), wording: Self.wording)
        let retrying = HealthCard.of(.delivery(.resourceLimited(text, retry: .syncRetrying)), wording: Self.wording)
        let usageCard = try #require(HealthCard.notices([announcement, usage], wording: Self.wording, limit: nil, dismissed: []))
        let newsCard = try #require(HealthCard.notices([announcement], wording: Self.wording, limit: nil, dismissed: []))
        let closedNews = HealthCard.notices([announcement], wording: Self.wording, limit: nil, dismissed: [announcement.event])

        // Assert
        #expect(suspended.kind == .warning && suspended.dismissible && suspended.title == "Your account is suspended")
        #expect(suspended.quotes == ["example.org says: \u{201C}Spam reports\u{201D}"])
        #expect(limited.buttons == [.contactAdministrator(try #require(URL(string: "mailto:admin@example.org")))] && limited.dismissible)
        #expect(limited.title == "example.org has reached a usage limit")
        #expect(retrying.buttons.isEmpty && !retrying.dismissible && retrying.quotes == ["Administrator: Priya in #ops"])
        #expect(usageCard.kind == .warning && !usageCard.dismissible && usageCard.fact == .notice(usage.event))
        #expect(usageCard.body == "example.org has reached its limit of monthly users. New connections are refused until an administrator raises it.")
        #expect(usageCard.buttons.map(BannerCopy.label(of:)) == ["Contact Administrator…", "Show Notice"])
        #expect(usageCard.quotes == ["and 1 more notice"])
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
        model.update(Self.facts(session: .softLoggedOut))
        model.dismiss(.session(.softLoggedOut))
        model.update(Self.facts())
        model.update(Self.facts(session: .softLoggedOut))
        let softAgain = model.tiers.card

        // Assert
        #expect(afterClosing == nil)
        #expect(afterRefusal == banner)
        #expect(softAgain == nil)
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
}

/// Banner actions that do nothing.
private struct NoBannerActions: BannerActions {
    /// Does nothing.
    func perform(_ button: BannerButton) {}
}
