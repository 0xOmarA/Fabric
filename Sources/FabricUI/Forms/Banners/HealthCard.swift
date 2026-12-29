internal import FabricStrings
package import FabricCore
package import FabricAPI
package import FabricPresentation
package import FabricRuntime
package import FabricSync
internal import FabricProtocol
internal import FabricNotify
package import Foundation

/// The account a card or line speaks about: its server's name and its user ID, as the wording of 3.20 names them.
nonisolated package struct HealthWording: Sendable, Equatable {
    /// The account's server ("example.org").
    package let server: String
    /// The account's user ID ("@you:example.org").
    package let user: String

    package init(user: UserId) {
        server = user.server.rawValue
        self.user = user.rawValue
    }

    /// Wording of its parts.
    package init(server: String, user: String) {
        self.server = server
        self.user = user
    }
}

/// The one tier-3 card of an account as it is drawn (DESIGN.md 3.20.3, 3.20.4, C37): its kind, its words, its buttons
/// leading to trailing (the main action last) and whether it has a close button.
nonisolated package struct HealthCard: Sendable, Equatable {
    /// What the card stands for: a health fact, or the active server notices by the event shown.
    nonisolated package enum Fact: Sendable, Equatable {
        case health(HealthBanner)
        /// The newest-ranked active server notice.
        case notice(EventId)
    }

    /// The fact.
    package let fact: Fact
    /// Warning or info; there is no red card.
    package let kind: BannerKind
    /// The bold first sentence.
    package let title: String
    /// The rest.
    package let body: String
    /// The server's quoted words.
    package let quotes: [String]
    /// A plain administrator contact, ready to display in the selectable line.
    package let administrator: String?
    /// The number of active notices behind this one, in display wording.
    package let additionalNotices: String?
    /// The buttons, the main action last.
    package let buttons: [BannerButton]
    /// Whether the card has a close button.
    package let dismissible: Bool

    package init(
        fact: Fact, kind: BannerKind, title: String, body: String, quotes: [String] = [],
        administrator: String? = nil, additionalNotices: String? = nil, buttons: [BannerButton], dismissible: Bool
    ) {
        self.fact = fact
        self.kind = kind
        self.title = title
        self.body = body
        self.quotes = quotes
        self.administrator = administrator
        self.additionalNotices = additionalNotices
        self.buttons = buttons
        self.dismissible = dismissible
    }

    /// The card of a tier-3 health fact (3.20.4's table): BannerCopy's first sentence is the title and the rest the
    /// body; the suspension and the resource limit take 3.20.5's words. `reason` is the server's `error` text of a
    /// restriction.
    package static func of(_ banner: HealthBanner, wording: HealthWording, reason: ServerMessage? = nil) -> HealthCard {
        let content = BannerContent(banner)
        switch banner {
        case .session(.restricted(.suspended)):
            return HealthCard(
                fact: .health(banner), kind: .warning, title: "Your account is suspended",
                body: "You can read your conversations, but \(wording.server) may refuse messages and other changes until it lifts the suspension.",
                quotes: reason.map { [said(by: wording.server, $0.revealForDisplay())] } ?? [], buttons: [], dismissible: true)
        case .delivery(.resourceLimited(let limit, let retry)):
            let contact = limit.adminContact.map { $0.revealForDisplay() }
            let link = contact.flatMap(Self.safeContact)
            let quotes = limit.message.map { [said(by: wording.server, $0.revealForDisplay())] } ?? []
            return HealthCard(
                fact: .health(banner), kind: .warning, title: "\(wording.server) has reached a usage limit",
                body: "\(wording.server) may refuse messages and other changes from \(wording.user) until an administrator raises the limit.",
                quotes: quotes, administrator: administratorLine(contact, link: link),
                buttons: link.map { [.contactAdministrator($0)] } ?? [], dismissible: retry == .awaitingUser)
        case .delivery(.sessionEnded):
            return HealthCard(
                fact: .health(banner), kind: .warning, title: "Your session ended.", body: "Sign in again; your messages and keys stay on this Mac.",
                buttons: [.reauthenticate], dismissible: true)
        case .storage(.unavailable(.full)), .session(.softLoggedOut):
            let (title, body) = split(BannerCopy.text(of: banner))
            return HealthCard(fact: .health(banner), kind: .warning, title: title, body: body, buttons: content.button.map { [$0] } ?? [], dismissible: true)
        case .session(.unsupportedStage):
            return HealthCard(
                fact: .health(banner), kind: .warning, title: BannerCopy.text(of: banner), body: "Update Fabric to keep using it.",
                buttons: [], dismissible: false)
        case .storage, .session, .delivery, .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount, .identityChanged, .thisMacUnverified,
            .recoveryNotSetUp, .recoveryKeyNotSaved, .backupKeyNotHere, .identitySetupNeedsYou, .changeNotSaved, .forwardFailure:
            let (title, body) = split(BannerCopy.text(of: banner))
            return HealthCard(fact: .health(banner), kind: .warning, title: title, body: body, buttons: content.button.map { [$0] } ?? [], dismissible: false)
        }
    }

    /// The card of the active server notices (3.20.5): a usage-limit notice before any announcement, then the newest;
    /// "and 1 more notice" for the rest. `limit` is the account's resource limit, whose contact a usage-limit notice
    /// without one takes, since the two are the same limit. `dismissed` are the announcements the user closed.
    package static func notices(_ notices: [ActiveServerNotice], wording: HealthWording, limit: ResourceLimit?, dismissed: Set<EventId>) -> HealthCard? {
        let shown = notices.filter { !dismissed.contains($0.event) || $0.noticeType == .usageLimitReached }
        guard let first = newest(shown.filter { $0.noticeType == .usageLimitReached }) ?? newest(shown) else {
            return nil
        }
        let usage = first.noticeType == .usageLimitReached
        let body: String =
            if usage, first.limitType == .monthlyActiveUser {
                "\(wording.server) has reached its limit of monthly users. New connections are refused until an administrator raises it."
            } else {
                first.body.revealForDisplay()
            }
        let contact = (first.adminContact ?? (usage ? limit?.adminContact.map { $0.revealForDisplay() } : nil))
        let link = contact.flatMap(safeContact)
        let others = shown.count - 1
        let additionalNotices = others > 0 ? (others == 1 ? "and 1 more notice" : "and \(others) more notices") : nil
        let buttons = (link.map { [BannerButton.contactAdministrator($0)] } ?? []) + [.showNotice(room: first.room, event: first.event)]
        return HealthCard(
            fact: .notice(first.event), kind: usage ? .warning : .info, title: "Message from \(wording.server)", body: body,
            administrator: administratorLine(contact, link: link), additionalNotices: additionalNotices, buttons: buttons, dismissible: !usage)
    }

    /// Wording for a contact that the card can display as text.
    private static func administratorLine(_ contact: String?, link: URL?) -> String? {
        guard link == nil, let contact, !contact.isEmpty else { return nil }
        return "Administrator: \(contact)"
    }

    /// The newest of `notices` by `origin_server_ts` (3.20.5), the later in the reading's order on a tie.
    private static func newest(_ notices: [ActiveServerNotice]) -> ActiveServerNotice? {
        notices.enumerated().max { ($0.element.originServerTimestamp, $0.offset) < ($1.element.originServerTimestamp, $1.offset) }?.element
    }

    /// An administrator contact as a link, only for `mailto:` and `https:` (3.20.5); anything else is shown as text.
    package static func safeContact(_ contact: String) -> URL? {
        guard let url = URL(string: contact.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(), ["mailto", "https"].contains(scheme) else {
            return nil
        }
        return url
    }

    /// "example.org says: “…”".
    private static func said(by server: String, _ text: String) -> String {
        "\(server) says: \u{201C}\(text)\u{201D}"
    }

    /// The first sentence and the rest.
    static func split(_ text: String) -> (String, String) {
        guard let end = text.range(of: ". ") else {
            return (text, "")
        }
        return (String(text[..<end.lowerBound]) + ".", String(text[end.upperBound...]))
    }
}

/// One footer line [C36] as it is drawn: its glyph, its sentence, at most one button, a progress fraction, and the fact
/// its close ✕ dismisses when the line is dismissible (only "This Mac isn't verified", 3.14.15).
nonisolated package struct HealthLine: Sendable, Equatable {
    package let help: String?
    /// The glyph in the row's glyph column (C36).
    nonisolated package enum Glyph: Sendable, Equatable {
        /// Waiting: a small spinner.
        case waiting
        /// Offline: `wifi.slash`.
        case offline
        /// Weather: the outline triangle.
        case weather
        /// Tier 2: the filled triangle, multicolour.
        case attention
        /// Notification permission is a preference, separate from account warnings.
        case notifications
        /// The history sync: `arrow.triangle.2.circlepath`, still, so a sync of hours draws no animation.
        case syncing
    }

    /// What a line's button does.
    nonisolated package enum Action: Sendable, Equatable {
        /// A fix, as the card's.
        case fix(BannerButton)
        /// Details…: a popover with the whole sentence.
        case details(String)
    }

    package let glyph: Glyph
    /// The sentence.
    package let text: String
    /// The button's title and action.
    package let button: (title: String, action: Action)?
    /// The progress, 0 to 1, for a migration.
    package let progress: Double?
    /// The fact the line's close ✕ dismisses, or nil for a line that goes only when its fact clears.
    package let dismissal: HealthBanner?
    /// The sidebar may add lines to keep the complete consequence readable.
    package let wrapsFullText: Bool
    /// Whether the footer never folds the line into "N more…": it needs the person now (this Mac unverified) or is a
    /// running sync's share (`footerRows(_:limit:)`).
    package let pinned: Bool
    /// Whether `other` is this line with other words only: the same glyph, action, dismissal, pinning and way of
    /// drawing, so its row stays the same element and only its words change (the history sync's share, LEAD-3).
    package func isSameFact(as other: HealthLine) -> Bool {
        glyph == other.glyph && button?.action == other.button?.action && (button == nil) == (other.button == nil) && dismissal == other.dismissal
            && pinned == other.pinned && wrapsFullText == other.wrapsFullText && linkOnly == other.linkOnly
            && (progress == nil) == (other.progress == nil)
    }

    /// Whether the line is its button alone, one line whose words are the link (`StatusLineView.Placement.link`).
    package var linkOnly: Bool {
        guard let button else {
            return false
        }
        return button.title == text
    }

    package init(
        glyph: Glyph, text: String, button: (title: String, action: Action)? = nil, progress: Double? = nil,
        dismissal: HealthBanner? = nil, wrapsFullText: Bool = false, pinned: Bool = false, help: String? = nil
    ) {
        self.help = help
        self.pinned = pinned
        self.glyph = glyph
        self.text = text
        self.button = button
        self.progress = progress
        self.dismissal = dismissal
        self.wrapsFullText = wrapsFullText
    }

    /// Lines are equal when they draw the same.
    package static func == (lhs: HealthLine, rhs: HealthLine) -> Bool {
        lhs.glyph == rhs.glyph && lhs.text == rhs.text && lhs.button?.title == rhs.button?.title && lhs.button?.action == rhs.button?.action
            && lhs.progress == rhs.progress && lhs.dismissal == rhs.dismissal && lhs.wrapsFullText == rhs.wrapsFullText
            && lhs.pinned == rhs.pinned && lhs.help == rhs.help
    }

    /// The footer's rows of `lines`, in rank order, when `limit` rows fit: every pinned line first and whole, in its
    /// order, whatever the limit; then the other lines in the rows left, and when they do not all fit, the first of them
    /// only while nothing is pinned, the rest standing as "N more…". `folded` counts the lines "N more…" stands for, 0
    /// when every line shows.
    package static func footerRows(_ lines: [HealthLine], limit: Int) -> (shown: [HealthLine], folded: Int) {
        let pinned = lines.filter(\.pinned)
        let others = lines.filter { !$0.pinned }
        let room = max(limit - pinned.count, 0)
        guard others.count > room else {
            return (pinned + others, 0)
        }
        let kept = max(room - 1, pinned.isEmpty ? 1 : 0)
        // One compact permission action fits where the disclosure would go.
        // Never turn "Allow notifications…" into an unrelated two-step menu.
        if others.count == kept + 1, others.last?.glyph == .notifications {
            return (pinned + others, 0)
        }
        return (pinned + others.prefix(kept), others.count - kept)
    }

    /// The line of a fact (MAP §20's wording): a tier-1 or tier-2 fact, or a lower-ranked tier-3 fact with its title and
    /// its first button.
    package static func of(_ banner: HealthBanner, wording: HealthWording, reason: ServerMessage? = nil) -> HealthLine {
        if let reminder = NotificationsBannerContent.of(banner) {
            return reminder.sidebarLine
        }
        switch banner {
        case .offline:
            return offline
        case .ownershipBlocked:
            return HealthLine(glyph: .waiting, text: "Waiting for Fabric's background item…")
        case .sealingKeyWaiting(.locked):
            return HealthLine(glyph: .waiting, text: "Keychain locked · Fabric will continue")
        case .sealingKeyWaiting:
            return HealthLine(glyph: .waiting, text: "Waiting for the Keychain…")
        case .openingAccount:
            return HealthLine(glyph: .waiting, text: "Opening your account…")
        case .storage(.unavailable(.unavailable)):
            return HealthLine(glyph: .weather, text: "Can't save right now · Fabric will keep trying")
        case .delivery(.agentOutdated):
            return HealthLine(glyph: .waiting, text: "Updating Fabric's background item…")
        case .delivery(.loginItemNeedsApproval):
            return HealthLine(glyph: .attention, text: "Fabric can't notify you while it's closed", button: ("Open Login Items…", .fix(.openLoginItems)))
        case .delivery(.agentNotRunning):
            return HealthLine(glyph: .attention, text: "Fabric can't notify you while it's closed", button: ("Open Settings…", .fix(.showSettings(.notifications))))
        case .delivery(.syncStalled):
            return details("Fabric hasn't heard from \(wording.server)", banner)
        case .delivery(.catchUpKeepsFailing):
            return details("Fabric stopped catching up", banner)
        case .delivery(.serverResponsesUnreadable):
            return details("\(wording.server)'s answers can't be read", banner)
        case .delivery(.posterStalled):
            return details("Notifications are stuck", banner)
        case .changeNotSaved(let change):
            return HealthLine(
                glyph: .attention, text: L10n.bannerChangeNotSaved(setting: BannerCopy.name(of: change.setting)),
                button: ("Details…", .details(BannerCopy.text(of: banner))), dismissal: banner)
        case .forwardFailure(let notice):
            let retry = BannerContent(banner).button
            return HealthLine(
                glyph: .weather, text: notice.text, button: retry.map { (BannerCopy.label(of: $0), .fix($0)) },
                dismissal: banner, wrapsFullText: true)
        default:
            // Ranked cards that lose their slot keep their title and first available remedy in the sidebar.
            let card = HealthCard.of(banner, wording: wording, reason: reason)
            return HealthLine(glyph: .attention, text: card.title, button: card.buttons.first.map { (BannerCopy.label(of: $0), .fix($0)) })
        }
    }

    /// The offline line (tier 1): `wifi.slash` and "Offline · Fabric will reconnect", the network path's own, 3 s after
    /// the path goes (3.20.2, C36). Only no path says it: the server out of reach with the path up is
    /// `serverUnreachable(_:)`'s line in its place.
    package static let offline = HealthLine(glyph: .offline, text: "Offline · Fabric will reconnect")

    /// The server out of reach while the network path is up (tier 1; ES 1.8.3's `serverUnreachable`, 3.20.2, MAP §21):
    /// the outline triangle (trouble is weather, C36) and "Can't reach example.org · Fabric will keep trying", in place
    /// of the offline line.
    package static func serverUnreachable(_ wording: HealthWording) -> HealthLine {
        HealthLine(glyph: .weather, text: "Can't reach \(wording.server) · Fabric will keep trying")
    }

    /// The line of a server too slow to send the rooms' details (`SnapshotStanding.serverSlow`, DC 6.5): the list and
    /// opened rooms work; the details wait for the next try.
    package static func snapshotsSlow(_ wording: HealthWording) -> HealthLine {
        HealthLine(glyph: .weather, text: "\(wording.server) is slow to send room details · Fabric will try again later")
    }

    package static func catchingUp(_ progress: CatchUpProgress) -> HealthLine {
        switch progress {
        case .slowLink: HealthLine(glyph: .waiting, text: "Catching up on a slow connection…")
        case .serverPreparing: HealthLine(glyph: .waiting, text: "Your server is preparing your messages…")
        }
    }

    /// The migration's line: "Updating your messages… 42%" with its bar.
    package static func migration(fraction: Double) -> HealthLine {
        let clamped = min(max(fraction, 0), 1)
        return HealthLine(glyph: .waiting, text: "Updating your messages… \(Int((clamped * 100).rounded(.down)))%", progress: clamped)
    }

    /// A server notice's line while a card ranks above it: "Message from example.org" with Show Notice.
    package static func notice(of card: HealthCard) -> HealthLine {
        HealthLine(glyph: .attention, text: card.title, button: card.buttons.last.map { (BannerCopy.label(of: $0), .fix($0)) })
    }

    /// A tier-2 line whose button opens the whole sentence.
    private static func details(_ text: String, _ banner: HealthBanner) -> HealthLine {
        HealthLine(glyph: .attention, text: text, button: ("Details…", .details(BannerCopy.text(of: banner))))
    }
}

extension HealthCard {
    /// The locked account's conversation card (3.20.6): C38's full page with the server's reason when the error carries
    /// one. An offered support document supplies the only possible action.
    @MainActor
    package static func lockedPage(
        wording: HealthWording, reason: ServerMessage?, contactSupport: (() -> Void)? = nil, appearance: DesignAppearance
    ) -> FullPageStateView {
        FullPageStateView.lockedAccount(
            server: wording.server, userID: wording.user, reason: reason?.revealForDisplay(), contactSupport: contactSupport, appearance: appearance)
    }
}
