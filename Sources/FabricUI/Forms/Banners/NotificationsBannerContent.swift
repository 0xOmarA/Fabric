package import FabricPresentation
internal import FabricNotify
package import FabricRuntime

/// The account fact that can occupy the window's foot band and its sidebar fallback.
/// Both placements use the same remedy. Notification permission has shorter sidebar copy.
nonisolated package struct NotificationsBannerContent: Sendable, Equatable {
    /// The sentence along the window's foot.
    package let sentence: String
    /// The remedy's link title.
    package let link: String
    /// What the link does.
    package let fix: BannerButton
    /// Bell for permission and lock for encryption reminders.
    package let glyph: String
    /// The same fact presented in the sidebar when another fact occupies the window's foot.
    package let sidebarLine: HealthLine

    /// The two placements of a reminder whose action is available.
    private init(
        sentence: String, link: String, fix: BannerButton, glyph: String, sidebarSentence: String? = nil,
        sidebarLink: String? = nil, sidebarDismissal: HealthBanner? = nil, sidebarWrapsFullText: Bool = false, sidebarPinned: Bool = false
    ) {
        self.sentence = sentence
        self.link = link
        self.fix = fix
        self.glyph = glyph
        sidebarLine = HealthLine(
            glyph: .attention, text: sidebarSentence ?? sentence, button: (sidebarLink ?? link, .fix(fix)),
            dismissal: sidebarDismissal, wrapsFullText: sidebarWrapsFullText, pinned: sidebarPinned)
    }

    /// The reminder for a chosen account fact, if it can occupy the window's foot.
    package static func of(_ banner: HealthBanner) -> NotificationsBannerContent? {
        switch banner {
        case .delivery(let problem):
            return of(problem)
        case .thisMacUnverified, .identitySetupNeedsYou, .recoveryNotSetUp, .recoveryKeyNotSaved, .backupKeyNotHere:
            guard let fix = BannerContent(banner).button else {
                return nil
            }
            let sentence = BannerCopy.text(of: banner)
            let link = BannerCopy.label(of: fix)
            let dismissal: HealthBanner? = switch banner {
            case .thisMacUnverified, .backupKeyNotHere: banner
            default: nil
            }
            let recovery = banner == .recoveryNotSetUp
            // This Mac unverified and identity setup stop it reading encrypted messages now: the footer never folds them
            // and shows their whole sentence; the recovery and key reminders may fold into "N more…".
            let needsYouNow = banner == .thisMacUnverified || banner == .identitySetupNeedsYou
            return NotificationsBannerContent(
                sentence: sentence, link: link, fix: fix, glyph: "\u{1F512}",
                sidebarSentence: recovery ? BannerCopy.recoverySidebar : nil, sidebarDismissal: dismissal, sidebarWrapsFullText: recovery || needsYouNow,
                sidebarPinned: needsYouNow)
        case .storage, .session, .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount, .identityChanged, .changeNotSaved, .forwardFailure:
            return nil
        }
    }

    /// Permission that was never asked for opens the system prompt. Permission that is off opens Settings.
    package static func of(_ problem: DeliveryProblem) -> NotificationsBannerContent? {
        guard case .notificationsNotAuthorized(let authorization) = problem, let fix = BannerContent.button(for: problem) else {
            return nil
        }
        let sentence = switch authorization {
        case .notDetermined: BannerCopy.notificationsBannerAsk
        case .denied, .alertsOff, .authorized: BannerCopy.notificationsBannerOff
        }
        return NotificationsBannerContent(
            sentence: sentence, link: BannerCopy.notificationsBannerLink, fix: fix, glyph: "\u{1F514}",
            sidebarSentence: "Notifications are off for Fabric", sidebarLink: "Turn On…", sidebarDismissal: .delivery(problem))
    }
}
