import FabricAPI
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// What the window draws of an account's trouble (DESIGN.md 3.20.4, 3.20.5, 3.20.6): one card by the ranking, a pinned
/// usage-limit notice standing for a resource limit, the notices' line under a higher card, nothing but lines while
/// the account is locked, the list's freshness as one tier-1 line, and the migration's line at the footer's foot.
@MainActor
struct WindowHealthTests {
    /// The account's wording.
    static let wording = HealthWording(server: "example.org", user: "@you:example.org")

    /// The tiers of `delivery` and `session`.
    static func tiers(session: SessionPresentation = .active, delivery: DeliveryHealth = .healthy) -> HealthTiers {
        HealthBanner.tiers(BannerFacts(session: session, delivery: delivery, connectivity: .online, identity: .verified, now: ManualTimeSource().timeSource.continuousNow))
    }

    /// A pinned notice of `type`.
    static func notice(_ event: String, type: ServerNoticeType, contact: String? = nil) throws -> ActiveServerNotice {
        ActiveServerNotice(
            room: try RoomId("!notices:example.org"), event: try EventId(event), body: UserText("A notice."), noticeType: type, adminContact: contact,
            limitType: nil, originServerTimestamp: 1_700_000_000_000)
    }

    /// One card per account: a usage-limit notice and a resource limit are one limit, so the notice's card stands for
    /// both and takes the error's contact; an announcement ranks below a resource limit and becomes the line "Message
    /// from example.org" with Show Notice; a locked account draws no card and no notice, and no line of a suspension its
    /// session's facts still hold when the board already reads the lock; a running migration is the footer's last line.
    @Test func oneCardPerAccountWithTheNoticeMerge() throws {
        // Arrange
        let limit = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: nil)
        let limited = Self.tiers(delivery: .degraded(.resourceLimited(limit, retry: .awaitingUser)))
        let usage = try Self.notice("$usage", type: .usageLimitReached)
        let news = try Self.notice("$news", type: .unknown("m.server_notice.announcement"))
        let locked = Self.tiers(session: .restricted(.locked), delivery: .degraded(.loginItemNeedsApproval))
        let stillSuspended = Self.tiers(session: .restricted(.suspended), delivery: .degraded(.loginItemNeedsApproval))

        // Act
        let merged = WindowHealth.drawn(
            tiers: limited, restriction: .unrestricted, notices: [usage], dismissedNotices: [], migration: .none, wording: Self.wording)
        let ranked = WindowHealth.drawn(
            tiers: limited, restriction: .unrestricted, notices: [news], dismissedNotices: [], migration: .running(processed: 3, total: 6),
            wording: Self.wording)
        let whileLocked = WindowHealth.drawn(
            tiers: locked, restriction: .restricted(.locked, reason: nil), notices: [usage], dismissedNotices: [], migration: .none, wording: Self.wording)
        let lockedOverSuspension = WindowHealth.drawn(
            tiers: stillSuspended, restriction: .restricted(.locked, reason: nil), notices: [], dismissedNotices: [], migration: .none, wording: Self.wording)

        // Assert
        #expect(merged.card?.fact == .notice(usage.event))
        #expect(merged.card?.buttons.first == .contactAdministrator(try #require(URL(string: "mailto:admin@example.org"))))
        #expect(merged.lines.isEmpty)
        #expect(ranked.card?.title == "example.org has reached a usage limit")
        #expect(ranked.lines.map(\.text) == ["Message from example.org", "Updating your messages… 50%"])
        #expect(ranked.lines.first?.button?.title == "Show Notice")
        #expect(ranked.lines.last?.progress == 0.5)
        #expect(whileLocked.card == nil)
        #expect(whileLocked.lines.map(\.text) == ["Fabric can't notify you while it's closed"])
        #expect(lockedOverSuspension.card == nil)
        #expect(lockedOverSuspension.lines.map(\.text) == ["Fabric can't notify you while it's closed"])
        #expect([merged, ranked, whileLocked, lockedOverSuspension].allSatisfy { $0.banner == nil })
    }

    /// A notifications permission problem is the banner along the window's foot (Slack's permission banner,
    /// `states/038`), never a footer line: the banner carries the fact its ✕ dismisses and the fix its link carries out,
    /// and the other lines stay; while the account is locked it is still the banner.
    @Test func notificationsPermissionIsTheFootBanner() {
        // Arrange
        let problem = DeliveryProblem.notificationsNotAuthorized(.denied)
        let denied = Self.tiers(delivery: .degraded(problem))
        let locked = Self.tiers(session: .restricted(.locked), delivery: .degraded(problem))

        // Act
        let drawn = WindowHealth.drawn(
            tiers: denied, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .running(processed: 3, total: 6), wording: Self.wording)
        let whileLocked = WindowHealth.drawn(
            tiers: locked, restriction: .restricted(.locked, reason: nil), notices: [], dismissedNotices: [], migration: .none, wording: Self.wording)

        // Assert
        #expect(drawn.banner?.fact == .delivery(problem))
        #expect(drawn.banner?.content.fix == .openNotificationPermissionSettings)
        #expect(drawn.banner?.content.sentence == "Notifications are off for Fabric.")
        #expect(drawn.lines.map(\.text) == ["Updating your messages… 50%"])
        #expect(drawn.card == nil)
        #expect(whileLocked.banner?.fact == .delivery(problem))
        #expect(!whileLocked.lines.contains { $0.text == "Notifications are off for Fabric" })
    }

    /// The list's freshness is a footer line [C36] drawn once and one way (DESIGN.md 3.20.2; F18 and F19 of the W14.15
    /// review): with the network path up, offline (the server out of reach) is `wifi.slash` with "Offline · Fabric will
    /// reconnect" at once, the same line the network path's offline fact draws, and never a second copy of it; while
    /// the path is gone the line is the path's own, which waits its 3 s grace, so the list's offline adds nothing before
    /// it; catching up adds no line of its own, the catch-up's progress line says it once it lasts; the first sync's
    /// skeleton reads "Loading rooms…"; a live list adds nothing; a restricted account adds nothing (its card or line
    /// says why the list is not current); the migration's line stays the last.
    @Test func listFreshnessIsAFooterLineDrawnOnce() throws {
        // Arrange
        let updating = StreamFreshness.catchingUp(since: try CommitSeq(3))
        let quiet = HealthTiers.none
        let networkOffline = HealthTiers(card: nil, lines: [.offline], catchingUp: nil)
        let preparing = HealthTiers(card: nil, lines: [], catchingUp: .serverPreparing)
        let draw = { (tiers: HealthTiers, restriction: RestrictionFact, migration: MigrationProgress, freshness: StreamFreshness, pathOffline: Bool) in
            WindowHealth.drawn(
                tiers: tiers, restriction: restriction, notices: [], dismissedNotices: [], migration: migration, wording: Self.wording,
                freshness: freshness, pathOffline: pathOffline
            ).lines
        }

        // Act
        let live = draw(quiet, .unrestricted, .none, .live, false)
        let unreachable = draw(quiet, .unrestricted, .none, .offline, false)
        let bothOffline = draw(networkOffline, .unrestricted, .none, .offline, true)
        let inTheGrace = draw(quiet, .unrestricted, .none, .offline, true)
        let catchingUp = draw(quiet, .unrestricted, .none, updating, false)
        let withProgress = draw(preparing, .unrestricted, .none, updating, false)
        let loading = draw(quiet, .unrestricted, .none, .neverLoaded, false)
        let migrating = draw(quiet, .unrestricted, .running(processed: 3, total: 6), .offline, false)
        let suspended = draw(quiet, .restricted(.suspended, reason: nil), .none, .offline, false)

        // Assert
        #expect(live.isEmpty)
        #expect(unreachable == [HealthLine(glyph: .offline, text: "Offline · Fabric will reconnect")])
        #expect(bothOffline == unreachable)
        #expect(inTheGrace.isEmpty)
        #expect(catchingUp.isEmpty)
        #expect(withProgress == [HealthLine(glyph: .waiting, text: "Your server is preparing your messages…")])
        #expect(loading == [HealthLine(glyph: .waiting, text: L10n.roomListLoading())])
        #expect(migrating.map(\.text) == ["Offline · Fabric will reconnect", "Updating your messages… 50%"])
        #expect(suspended.isEmpty)
    }
}
