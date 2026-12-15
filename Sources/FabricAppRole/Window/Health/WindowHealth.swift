internal import AppKit
internal import FabricAPI
internal import FabricComponents
package import FabricCore
package import FabricPresentation
package import FabricRuntime
package import FabricSync
package import FabricUI

/// The shown account's trouble in the window (DESIGN.md 3.20): the one tier-3 card [C37] in the conversation card's
/// status slot, the tier-1 and tier-2 footer lines [C36] in the list pane's bottom accessory, the band for immediate
/// account reminders along the window's foot, and the locked account's two views (3.20.6) in `LockedAccountSlots`.
///
/// The card is the highest of 3.20.4's ranking: the health cards in severity order, the suspension, the resource limit,
/// then the active server notices (a pinned usage-limit notice stands for a resource limit, in its place). Every other
/// card becomes a tier-2 line on top of the footer; the list's stream standing (the server out of reach, the first
/// sync's skeleton: `RoomListText.freshnessLine`), the catch-up's and the migration's progress are tier-1 lines at its
/// foot, so the list pane draws no status line of its own and each fact is drawn once, one way. A locked account shows no card: the
/// window's locked state instead.
///
/// ```swift
/// window.windowHealth.show(session)
/// ```
@MainActor
package final class WindowHealth {
    /// The card's host in the status slot.
    package let card: HealthBannerView
    /// The footer in the list pane's bottom accessory.
    package let footer: HealthLinesView
    /// The status slot's controller.
    private let cardController: NoticeCardSlotController
    /// The list pane's bottom accessory.
    private let footerController: StatusLineAccessoryController
    /// Where the buttons of the card and the lines lead: the shown session's fixes.
    private let relay = BannerActionRelay()
    /// The window.
    private weak var window: MainWindowController?
    /// The shown session.
    private weak var session: AccountSession?
    /// The announcements the user closed this launch, by event (3.20.5).
    private var dismissedNotices: Set<EventId> = []
    /// Whether the card and the footer are in the window.
    private var installed = false
    /// The window's resizes, which set how many notices the footer shows whole (`HealthLinesView.rowLimit`).
    private var resizeObservation: NotificationObservation?
    /// The notices' re-reads, each on the main actor's next turn.
    private let tasks = ModelTasks()
    /// The locked state last applied to the shown session, with the reason its views show; none until applied.
    private var locked: LockedViewsState?
    /// Where the card's and the locked page's announcements go (3.20.7).
    private let poster: any AccessibilityPosting

    /// The window's health over `window`.
    package init(window: MainWindowController) {
        self.window = window
        poster = window.parts.poster
        card = HealthBannerView(actions: relay, poster: poster)
        footer = HealthLinesView(actions: relay, options: window.shell.options)
        cardController = NoticeCardSlotController(host: card)
        footerController = StatusLineAccessoryController(footer: footer, initialWidth: MainSplitViewController.listWidth)
        card.dismissed = { [weak self] card in
            self?.dismiss(card)
        }
        footer.dismissed = { [weak self] fact in
            self?.session?.health.dismiss(fact)
            self?.refresh()
        }
    }

    /// Shows `session`'s trouble, or none when no account shows.
    package func show(_ session: AccountSession?) {
        install()
        if self.session !== session {
            footer.closeDetail()
            window?.restrictionAlerts.shownScopeChanged()
            self.session = session
            locked = nil
            follow(session)
        }
        refresh()
    }

    /// Gives the footer its row limit for the list pane's height now and at every resize of the window; the pane runs
    /// the height of the window's content below the toolbar, which the window knows before the split lays out.
    private func followListHeight() {
        guard let window, let host = window.window else {
            return
        }
        let apply = { [weak self, weak host] in
            guard let self, let height = host?.contentLayoutRect.height, height > 0 else {
                return
            }
            self.footer.rowLimit = HealthLinesView.rowLimit(forListHeight: height)
        }
        apply()
        resizeObservation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: host, delivery: .duringPost) {
            apply()
        }
    }

    /// Puts the card in the status slot and the footer under the list pane, once; the shown list follows the footer's
    /// height, so its "Unread mentions" capsule floats above the top line (3.4.8).
    private func install() {
        guard !installed, let window else {
            return
        }
        installed = true
        window.slots.fill(.statusCard, with: cardController)
        window.split.listItem.addBottomAlignedAccessoryViewController(footerController)
        followListHeight()
        footerController.heightFollower = { [weak self] _ in
            guard let self, let session = self.session else {
                return
            }
            let changed = self.placeFoot(of: session)
            guard changed else {
                return
            }
            // The ring mirror sits 8 pt above the footer's top line (3.25.3), measured where the footer is drawn. Its new
            // height is applied by the layout pass under way (a line rewrapping at the pane's width) or the next one, which
            // may come after `refresh` placed the mirror: placed again on the next turn, once that pass has run.
            self.placeRingMirrorsOnNextTurn()
        }
        // AppKit shows the footer and gives it its frame on its own pass, which may come after every placement the lines
        // and their height asked for, each of which then found the footer hidden or at its old height: the footer's own
        // report that it moved, grew or was shown places the mirror again, so it never stays over the footer's lines.
        footer.placementChanged = { [weak self] in
            guard let self else {
                return
            }
            if let session = self.session {
                self.placeFoot(of: session)
            }
            self.placeRingMirrorsOnNextTurn()
        }
    }

    /// Has `session`'s sidebar measure again how much of its content the footer covers, so every view of the list pane
    /// ends above the notices (`SessionSidebarController.footInset`); asks for a layout of the sidebar too, since AppKit
    /// may still be moving the content. Returns whether the cover changed.
    @discardableResult
    private func placeFoot(of session: AccountSession) -> Bool {
        if session.sidebar.foot !== footer {
            session.sidebar.foot = footer
        }
        session.sidebar.viewIfLoaded?.needsLayout = true
        return session.sidebar.placeFoot()
    }

    /// Places the ring mirrors again on the next turn, once the layout pass under way has applied the footer's frame, as
    /// work of the shown account's scope (a tracked task); without a shown account nothing rings in this window.
    private func placeRingMirrorsOnNextTurn() {
        session?.ui.spawn { [weak self] _ in
            self?.window?.placeRingMirrors()
        }
    }

    /// Follows `session`'s server notices, its list's stream standing and its history sync, which are not health facts
    /// (its health and migration call `changed`).
    private func follow(_ session: AccountSession?) {
        guard let session else {
            return
        }
        let history = session.syncPage.overview?.activity
        withObservationTracking {
            _ = session.serverNotices.current
            _ = session.listModel.standing
            _ = session.listModel.bootstrap
            _ = session.syncPage.overview
        } onChange: { [weak self, weak session] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak session] in
                    guard let self, let session, self.session === session else {
                        return
                    }
                    self.follow(session)
                    self.refresh()
                    if history != .complete, session.syncPage.overview?.activity == .complete {
                        self.window?.historySyncCompleted(in: session)
                    }
                }
            }
        }
    }

    /// Match the surface under the footer, including DMs when they share Home’s dark sidebar.
    private var sidebarPalette: HealthLinePalette {
        guard let window, let session = window.session else { return .listPane }
        if case .restricted(.locked, _) = session.health.restriction { return .listPane }
        guard session.sidebar.replacement == nil else { return .mentions }
        let palette = session.list.sidebarPalette
        let native = window.window?.effectiveAppearance ?? footer.effectiveAppearance
        return palette.painting(in: palette.appearance(native)) == .workspace ? .listPane : .mentions
    }

    /// Updates the footer when the sidebar switches surfaces without changing any health facts.
    func refreshSidebarPalette() {
        footer.show(footer.lines, palette: sidebarPalette)
    }

    /// The active storage problem of the shown account, also used at the head of Settings › Storage.
    private let storageNotice = ObservedValue<HealthCard?>(nil)

    /// The same card the window draws for an active storage problem, when it has one to show.
    package var storageWarning: HealthCard? { storageNotice.value }

    /// Publishes a changed storage card or clears one that no longer applies to this account.
    private func showStorageWarning(_ card: HealthCard?) {
        let storage: HealthCard? = if let card, case .health(.storage) = card.fact { card } else { nil }
        if storage != storageNotice.value {
            storageNotice.value = storage
        }
    }

    /// Draws the card, the footer and the locked state from the shown session's facts.
    package func refresh() {
        let supportAccount = (session?.surface.key).flatMap { key in
            window?.restrictionAlerts.offersSupport(for: key) == true ? key : nil
        }
        window?.timeline.accountWithServerSupport = supportAccount
        window?.threadCard.timeline.accountWithServerSupport = supportAccount
        guard let session else {
            relay.target = nil
            card.show(nil)
            showStorageWarning(nil)
            footer.show([])
            showBanner(nil)
            apply(.active)
            return
        }
        relay.target = session.health.actions
        window?.restrictionAlerts.observe(session.health.restriction, of: session)
        window?.refreshSearchConnection(for: session)
        let drawn = Self.drawn(
            tiers: session.health.tiers, restriction: session.health.restriction, notices: session.serverNotices.current.notices,
            dismissedNotices: dismissedNotices, migration: session.migrationProgress, wording: HealthWording(user: session.surface.account.userId),
            standing: session.listModel.standing, bootstrap: session.listModel.bootstrap, pathOffline: session.health.isOffline)
        card.show(drawn.card)
        showStorageWarning(drawn.card)
        let lines = footer.lines
        let shownLines = HealthLine.withHistorySync(drawn.lines, session.syncPage.overview)
        footer.show(shownLines, palette: sidebarPalette)
        placeFoot(of: session)
        let bannerChanged = showBanner(drawn.banner)
        if lines.count != shownLines.count || bannerChanged {
            // The ring mirror sits 8 pt above the footer lines when they show (3.25.3), and the banner moves the pane's foot.
            window?.placeRingMirrors()
        }
        switch session.health.restriction {
        case .restricted(.locked, let reason):
            apply(.locked(
                reason: reason, wording: HealthWording(user: session.surface.account.userId),
                support: window?.restrictionAlerts.offersSupport(for: session.surface.key) == true))
        case .restricted(.suspended, _), .unrestricted:
            apply(.active)
        }
    }

    /// Ranks the account's card, footer lines and across-window reminder. Optional notification permission and
    /// recovery setup use footer lines while the transcript is available. A locked account keeps its reachability
    /// explanation and notification permission band. The server out of reach (`serverUnreachable`, the network path
    /// up) is "Can't reach example.org · Fabric will keep trying" at once, since the freshness board counted the failures
    /// first (ES 1.3.7), in place of the offline line; no path (`noPath`) adds nothing, the path's own offline line
    /// says it after its 3 s (C36). While the path is gone (`pathOffline`) the list's offline adds nothing either way,
    /// so the two never show together. A server too slow to send the rooms' details (`bootstrap` `serverSlow`, DC 6.5)
    /// is a tier-1 line after them, unless the account is restricted.
    package static func drawn(
        tiers: HealthTiers, restriction: RestrictionFact, notices: [ActiveServerNotice], dismissedNotices: Set<EventId>, migration: MigrationProgress,
        wording: HealthWording, standing: StreamStanding = .answering(.live), bootstrap: SnapshotStanding = .fetching, pathOffline: Bool = false
    ) -> (card: HealthCard?, lines: [HealthLine], banner: DrawnBanner?) {
        let locked = if case .restricted(.locked, _) = restriction { true } else { false }
        let unrestricted = if case .unrestricted = restriction { true } else { false }
        let banner = tiers.lines.lazy.compactMap { fact -> DrawnBanner? in
            guard usesWindowBand(fact, locked: locked) else { return nil }
            return NotificationsBannerContent.of(fact).map { DrawnBanner(fact: fact, content: $0) }
        }.first
        let showsStream = unrestricted || (locked && standing == .serverUnreachable)
        let connected = showsStream && !(pathOffline && standing.freshness == .offline)
        let drawn = drawnCardAndLines(
            tiers: tiers, restriction: restriction, notices: notices, dismissedNotices: dismissedNotices, migration: migration, wording: wording,
            except: banner?.fact, standing: connected ? standing : .answering(.live))
        var lines = drawn.lines
        if unrestricted, case .serverSlow = bootstrap {
            lines.append(HealthLine.snapshotsSlow(wording))
        }
        return (drawn.card, lines, banner)
    }

    /// The window band is reserved for an immediate account reminder or permission on the locked page.
    private static func usesWindowBand(_ fact: HealthBanner, locked: Bool) -> Bool {
        if locked { return allowsWhileLocked(fact) }
        switch fact {
        case .delivery(.notificationsNotAuthorized), .recoveryNotSetUp: return false
        default: return true
        }
    }

    /// A locked account can still change system notification permission. Its security setup actions wait until unlock.
    private static func allowsWhileLocked(_ fact: HealthBanner) -> Bool {
        if case .delivery = fact {
            return true
        }
        return NotificationsBannerContent.of(fact) == nil
    }

    /// The card and the lines of the facts but `banner`'s.
    private static func drawnCardAndLines(
        tiers: HealthTiers, restriction: RestrictionFact, notices: [ActiveServerNotice], dismissedNotices: Set<EventId>, migration: MigrationProgress,
        wording: HealthWording, except banner: HealthBanner?, standing: StreamStanding
    ) -> (card: HealthCard?, lines: [HealthLine]) {
        let reason: ServerMessage? = if case .restricted(_, let reason) = restriction { reason } else { nil }
        let cards = [tiers.card].compactMap { $0 } + tiers.lines.filter { $0.tier == .card }
        let others = tiers.lines.filter { $0.tier != .card && $0 != banner }
        let limit: ResourceLimit? = cards.lazy.compactMap { banner -> ResourceLimit? in
            if case .delivery(.resourceLimited(let limit, _)) = banner { limit } else { nil }
        }.first
        var ranked: [RankedCard] = cards.map { .health($0) }
        if case .restricted(.locked, _) = restriction {
            // The board's lock is the account's restriction now: a restriction card the session's facts have not caught
            // up with yet (the suspension the lock replaced) draws no line.
            let current = cards.filter { fact in
                if case .session(.restricted) = fact { return false }
                return allowsWhileLocked(fact)
            }
            let available = others.filter(allowsWhileLocked)
            return (nil, current.map { HealthLine.of($0, wording: wording, reason: reason) }
                + Self.lines(others: available, tiers: tiers, migration: migration, wording: wording, reason: reason, standing: standing))
        }
        if let notice = HealthCard.notices(notices, wording: wording, limit: limit, dismissed: dismissedNotices) {
            let usage = notice.kind == .warning
            if usage, let index = ranked.firstIndex(where: { if case .health(.delivery(.resourceLimited)) = $0 { true } else { false } }) {
                ranked[index] = .notice(notice)
            } else {
                ranked.append(.notice(notice))
            }
        }
        let card: HealthCard? = ranked.first.map { entry in
            switch entry {
            case .health(let banner): HealthCard.of(banner, wording: wording, reason: reason)
            case .notice(let notice): notice
            }
        }
        let ranks: [HealthLine] = ranked.dropFirst().map { entry in
            switch entry {
            case .health(let banner): HealthLine.of(banner, wording: wording, reason: reason)
            case .notice(let notice): HealthLine.notice(of: notice)
            }
        }
        let lines = ranks + Self.lines(others: others, tiers: tiers, migration: migration, wording: wording, reason: reason, standing: standing)
        return (card, lines)
    }

    /// The tier-2 and tier-1 lines, the list's stream standing, then the catch-up's and the migration's progress.
    private static func lines(
        others: [HealthBanner], tiers: HealthTiers, migration: MigrationProgress, wording: HealthWording, reason: ServerMessage?, standing: StreamStanding
    ) -> [HealthLine] {
        var lines = others.map { HealthLine.of($0, wording: wording, reason: reason) }
        if let line = RoomListText.freshnessLine(standing, wording: wording), !lines.contains(line) {
            // A server out of reach leads the lines: it says why nothing new arrives, which a setting's reminder does
            // not, so it never folds under "N more…" behind one (N28L-5).
            if case .serverUnreachable = standing {
                lines.insert(line, at: 0)
            } else {
                lines.append(line)
            }
        }
        if let progress = tiers.catchingUp {
            lines.append(HealthLine.catchingUp(progress))
        }
        if case .running = migration {
            lines.append(HealthLine.migration(fraction: migration.fraction))
        }
        return lines
    }

    /// The banner the window shows, if any.
    private var banner: DrawnBanner?

    /// Shows `drawn` along the window's foot, or takes the banner away; whether that changed anything.
    @discardableResult
    private func showBanner(_ drawn: DrawnBanner?) -> Bool {
        guard drawn != banner, let window else {
            return false
        }
        banner = drawn
        guard let drawn else {
            window.shell.footBanner = nil
            return true
        }
        let relay = relay
        window.shell.footBanner = NotificationsBannerView(content: drawn.content, options: window.shell.options) {
            relay.perform(drawn.content.fix)
        } close: { [weak self] in
            self?.session?.health.dismiss(drawn.fact)
            self?.refresh()
        }
        return true
    }

    /// The user closed `card`: a health fact stops ranking, an announcement stays closed until another is pinned.
    private func dismiss(_ card: HealthCard) {
        switch card.fact {
        case .health(let banner): session?.health.dismiss(banner)
        case .notice(let event): dismissedNotices.insert(event)
        }
        refresh()
    }

    /// Shows or takes away the locked views (3.20.6), and the shell's controls the lock disables, from the restriction
    /// board's fact: once for each state of each shown session.
    ///
    /// A lock that arrives is announced once, with the page's title (3.20.7): the list and the conversation vanish for a
    /// VoiceOver user too, and no card speaks, since a locked account shows none. A new reason for the same lock redraws
    /// the page and says nothing more; a lock that lifts and comes back is a new lock and is announced again.
    private func apply(_ state: LockedViewsState) {
        guard state != locked, let window else {
            return
        }
        let arriving = if case .some(.locked) = locked { false } else { true }
        locked = state
        switch state {
        case .active:
            window.applyLock(.active)
            window.refreshShell()
        case .locked(let reason, let wording, let support):
            let appearance = DesignAppearance(window.window?.effectiveAppearance ?? NSAppearance.currentDrawing())
            let list = ListStateView(
                symbol: .personCropCircleBadgeExclamationmark, title: "Account Locked", body: "Ask your server's administrator to unlock it.",
                appearance: appearance)
            let contact: (() -> Void)? = support ? { [weak window, weak session = self.session] in
                if let window, let session, case .restricted(.locked, _) = session.health.restriction {
                    window.restrictionAlerts.showSupport(for: session, restriction: .locked)
                }
            } : nil
            let page = HealthCard.lockedPage(wording: wording, reason: reason, contactSupport: contact, appearance: appearance)
            window.lockedSlots.register(LockedAccountViews(sidebar: list, pane: page))
            window.applyLock(.locked)
            window.closeRightCardForLock()
            window.refreshShell()
            if arriving {
                poster.announce(page.headlineLabel.stringValue, priority: .high, from: page)
            }
        }
    }
}

/// The notifications banner the window draws: its fact, which its ✕ dismisses, and what it says.
package struct DrawnBanner: Equatable {
    /// The health fact it stands for.
    package let fact: HealthBanner
    /// What it says and does.
    package let content: NotificationsBannerContent
}

/// A card candidate in 3.20.4's ranking.
private enum RankedCard {
    /// A health fact's card.
    case health(HealthBanner)
    /// The server notices' card.
    case notice(HealthCard)
}

/// Whether the locked views show, and with what.
private enum LockedViewsState: Equatable {
    /// Not locked.
    case active
    /// Locked, with the server's reason.
    case locked(reason: ServerMessage?, wording: HealthWording, support: Bool)
}

/// Hands the card's and the lines' buttons to the shown session's fixes.
@MainActor
private final class BannerActionRelay: BannerActions {
    /// The shown session's fixes.
    var target: (any BannerActions)?

    /// Carries out `button` through the target.
    func perform(_ button: BannerButton) {
        target?.perform(button)
    }
}
