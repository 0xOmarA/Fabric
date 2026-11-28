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
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// What the window draws of an account's trouble (DESIGN.md 3.20.4, 3.20.5, 3.20.6): one card by the ranking, a pinned
/// usage-limit notice standing for a resource limit, the notices' line under a higher card, nothing but lines while
/// the account is locked, the list's stream standing as one tier-1 line, and the migration's line at the footer's foot.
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

    /// A server too slow to send the rooms' details (the bootstrap's `serverSlow`) is a tier-1 footer line naming the
    /// server; while the snapshots are fetched as usual, and while the account is locked, there is none.
    @Test func slowSnapshotsAreAFooterLineNamingTheServer() {
        // Arrange
        let healthy = Self.tiers()
        let locked = Self.tiers(session: .restricted(.locked))

        // Act
        let slow = WindowHealth.drawn(
            tiers: healthy, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording, bootstrap: .serverSlow)
        let fetching = WindowHealth.drawn(
            tiers: healthy, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording, bootstrap: .fetching)
        let whileLocked = WindowHealth.drawn(
            tiers: locked, restriction: .restricted(.locked, reason: nil), notices: [], dismissedNotices: [], migration: .none, wording: Self.wording,
            bootstrap: .serverSlow)

        // Assert
        #expect(slow.lines.map(\.text) == ["example.org is slow to send room details · Fabric will try again later"])
        #expect(slow.card == nil)
        #expect(fetching.lines.isEmpty)
        #expect(!whileLocked.lines.contains(HealthLine.snapshotsSlow(Self.wording)))
    }

    /// Optional permission and recovery setup stay in the sidebar while the transcript is visible.
    @Test func permissionAndRecoveryKeepTheConversationHeight() {
        // Arrange
        let problem = DeliveryProblem.notificationsNotAuthorized(.denied)
        let permission = HealthBanner.delivery(problem)
        let denied = Self.tiers(delivery: .degraded(problem))
        let recovery = NotificationsBannerContent.of(.recoveryNotSetUp)?.sidebarLine
        let visible = HealthTiers(card: denied.card, lines: denied.lines + [.recoveryNotSetUp], catchingUp: denied.catchingUp)
        let locked = Self.tiers(session: .restricted(.locked), delivery: .degraded(problem))

        // Act
        let drawn = WindowHealth.drawn(
            tiers: visible, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .running(processed: 3, total: 6), wording: Self.wording)
        let whileLocked = WindowHealth.drawn(
            tiers: locked, restriction: .restricted(.locked, reason: nil), notices: [], dismissedNotices: [], migration: .none, wording: Self.wording)

        // Assert
        #expect(drawn.banner == nil && drawn.card == nil)
        #expect(drawn.lines.count == 3)
        #expect(drawn.lines.first?.button?.action == .fix(.openNotificationPermissionSettings))
        #expect(drawn.lines.first?.dismissal == permission)
        #expect(drawn.lines.dropFirst().first == recovery)
        #expect(drawn.lines.last?.text == "Updating your messages… 50%")
        #expect(whileLocked.banner?.fact == .delivery(problem))
        #expect(!whileLocked.lines.contains { $0.text == "Notifications are off for Fabric" })
    }

    /// Catches a duplicated reminder or a missing sidebar remedy when two facts compete for the foot band.
    @Test func competingRemindersUseOnePlacementEach() throws {
        // Arrange
        let permission = HealthBanner.delivery(.notificationsNotAuthorized(.denied))
        let backup = HealthBanner.backupKeyNotHere
        let together = HealthTiers(card: nil, lines: [permission, backup], catchingUp: nil)
        let afterPermission = HealthTiers(card: nil, lines: [backup], catchingUp: nil)

        // Act
        let competing = WindowHealth.drawn(
            tiers: together, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording)
        let promoted = WindowHealth.drawn(
            tiers: afterPermission, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording)

        // Assert
        #expect(competing.banner?.fact == backup)
        #expect(competing.lines.count == 1)
        let fallback = try #require(competing.lines.first)
        #expect(fallback.button?.action == .fix(.openNotificationPermissionSettings))
        #expect(fallback.dismissal == permission)
        #expect(promoted.banner?.fact == backup)
        #expect(promoted.banner?.content.fix == .restoreFromRecoveryKey)
        #expect(promoted.lines.isEmpty)
    }

    /// With the server out of reach, "Can't reach …" leads the window's foot lines, before a notification reminder or
    /// recovery's, so the two-row footer shows it and folds the reminders (N28L-5: it folded under "2 more…" behind the
    /// notifications reminder, and no visible word said the server could not be reached).
    @Test func anUnreachableServerLeadsTheFootLines() {
        // Arrange
        let notifications = HealthBanner.delivery(.notificationsNotAuthorized(.notDetermined))
        let tiers = HealthTiers(card: nil, lines: [notifications, .recoveryNotSetUp], catchingUp: nil)

        // Act
        let drawn = WindowHealth.drawn(
            tiers: tiers, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording,
            standing: .serverUnreachable)
        let shown = HealthLine.footerRows(drawn.lines, limit: 2)

        // Assert
        #expect(drawn.lines.first == HealthLine.serverUnreachable(Self.wording))
        #expect(shown.shown.first == HealthLine.serverUnreachable(Self.wording))
    }

    /// The lock keeps one reachability explanation and notification permission while hiding recovery in both placements.
    @Test func lockKeepsReachabilityAndPermissionWithoutOfferingRecovery() {
        // Arrange
        let restriction = RestrictionFact.restricted(.locked, reason: nil)
        let denied = HealthBanner.delivery(.notificationsNotAuthorized(.denied))
        let recovery = HealthBanner.recoveryNotSetUp
        let withReminders = HealthTiers(card: nil, lines: [recovery, denied], catchingUp: nil)
        let offlineTiers = HealthTiers(card: nil, lines: [.offline, recovery], catchingUp: nil)

        // Act
        let unreachable = WindowHealth.drawn(
            tiers: withReminders, restriction: restriction, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording,
            standing: .serverUnreachable)
        let offline = WindowHealth.drawn(
            tiers: offlineTiers, restriction: restriction, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording,
            standing: .serverUnreachable, pathOffline: true)
        let unlocked = WindowHealth.drawn(
            tiers: offlineTiers, restriction: .unrestricted, notices: [], dismissedNotices: [], migration: .none, wording: Self.wording)

        // Assert
        #expect(unreachable.card == nil && unreachable.banner?.fact == denied)
        #expect(unreachable.lines == [HealthLine.serverUnreachable(Self.wording)])
        #expect(offline.card == nil && offline.banner == nil && offline.lines == [.offline])
        #expect(unlocked.banner == nil && unlocked.lines.last?.button?.action == .fix(.setUpRecovery))
    }

    /// An action from a former reminder cannot start recovery while the account is locked.
    @Test(.scratchDirectory) func staleRecoveryActionDoesNotOpenAFormUnderLock() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 0)
        let window = open.window
        let process = try #require(open.composition.process)
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let actions = try #require(open.session.health.actions as? WindowBannerActions)

        // Act
        actions.perform(.setUpRecovery)
        let form = window.form
        let performed = actions.performed
        await open.close()

        // Assert
        #expect(form == nil)
        #expect(!performed.contains(.setUpRecovery))
    }

    /// The list's stream standing is a footer line [C36] drawn once and one way, worded from the board's standing
    /// (DESIGN.md 3.20.2, ES 1.8.3, MAP §21; F18 and F19 of the W14.15 review): the server out of reach while the
    /// network path is up (`serverUnreachable`) reads "Can't reach example.org · Fabric will keep trying" with the
    /// outline triangle, at once, in place of the offline line, never "Offline · Fabric will reconnect"; no path
    /// (`noPath`) adds nothing, so the line is the path's own, after its 3 s grace, drawn once, and nothing while the
    /// path's return waits for an answer; while the path is gone an unreachable server adds nothing beside the path's
    /// line; server trouble adds no line of the list's; catching up adds no line of its own, the catch-up's progress line
    /// says it once it lasts; the first sync's skeleton reads "Loading rooms…"; a live list adds nothing; a restricted
    /// account adds nothing (its card or line says why the list is not current); the migration's line stays the last.
    @Test func listFreshnessIsAFooterLineDrawnOnce() throws {
        // Arrange
        let updating = StreamStanding.answering(.catchingUp(since: try CommitSeq(3)))
        let quiet = HealthTiers.none
        let networkOffline = HealthTiers(card: nil, lines: [.offline], catchingUp: nil)
        let preparing = HealthTiers(card: nil, lines: [], catchingUp: .serverPreparing)
        let canNotReach = HealthLine(glyph: .weather, text: "Can't reach example.org · Fabric will keep trying")
        let pathLine = HealthLine(glyph: .offline, text: "Offline · Fabric will reconnect")
        let draw = { (tiers: HealthTiers, restriction: RestrictionFact, migration: MigrationProgress, standing: StreamStanding, pathOffline: Bool) in
            WindowHealth.drawn(
                tiers: tiers, restriction: restriction, notices: [], dismissedNotices: [], migration: migration, wording: Self.wording,
                standing: standing, pathOffline: pathOffline
            ).lines
        }

        // Act
        let live = draw(quiet, .unrestricted, .none, .answering(.live), false)
        let unreachable = draw(quiet, .unrestricted, .none, .serverUnreachable, false)
        let troubled = draw(quiet, .unrestricted, .none, .serverTrouble(.live), false)
        let noPath = draw(networkOffline, .unrestricted, .none, .noPath, true)
        let inTheGrace = draw(quiet, .unrestricted, .none, .noPath, true)
        let reconnecting = draw(quiet, .unrestricted, .none, .noPath, false)
        let unreachableWithoutPath = draw(networkOffline, .unrestricted, .none, .serverUnreachable, true)
        let catchingUp = draw(quiet, .unrestricted, .none, updating, false)
        let withProgress = draw(preparing, .unrestricted, .none, updating, false)
        let loading = draw(quiet, .unrestricted, .none, .answering(.neverLoaded), false)
        let migrating = draw(quiet, .unrestricted, .running(processed: 3, total: 6), .serverUnreachable, false)
        let suspended = draw(quiet, .restricted(.suspended, reason: nil), .none, .serverUnreachable, false)

        // Assert
        #expect(live.isEmpty)
        #expect(unreachable == [canNotReach])
        #expect(troubled.isEmpty)
        #expect(noPath == [pathLine])
        #expect(inTheGrace.isEmpty)
        #expect(reconnecting.isEmpty)
        #expect(unreachableWithoutPath == [pathLine])
        #expect(catchingUp.isEmpty)
        #expect(withProgress == [HealthLine(glyph: .waiting, text: "Your server is preparing your messages…")])
        #expect(loading == [HealthLine(glyph: .waiting, text: L10n.roomListLoading())])
        #expect(migrating.map(\.text) == ["Can't reach example.org · Fabric will keep trying", "Updating your messages… 50%"])
        #expect(suspended.isEmpty)
    }
}
