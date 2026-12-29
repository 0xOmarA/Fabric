package import FabricPresentation
internal import FabricNotify
internal import FabricStrings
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
    /// A complete shorter sentence the window's foot band shows when the full one does not fit its width; nil cuts it.
    package let shortSentence: String?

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
            // and shows their whole sentence; the recovery and key reminders may fold into "N more…". This Mac's reminder
            // has a whole shorter sentence for a window too narrow for the full one along its foot (the critic's A129).
            let needsYouNow = banner == .thisMacUnverified || banner == .identitySetupNeedsYou
            return NotificationsBannerContent(
                sentence: sentence, link: link, fix: fix, glyph: "\u{1F512}",
                sidebarLine: HealthLine(
                    glyph: .attention, text: recovery ? "Recovery key missing" : sentence, button: (link, .fix(fix)),
                    dismissal: dismissal, wrapsFullText: recovery || needsYouNow, pinned: needsYouNow, help: recovery ? sentence : nil),
                shortSentence: banner == .thisMacUnverified ? L10n.bannerThisMacUnverifiedShort() : nil)
        case .storage, .session, .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount, .identityChanged, .changeNotSaved, .forwardFailure:
            return nil
        }
    }

    /// Permission that was never asked for opens the system prompt. Permission that is off opens Settings.
    package static func of(_ problem: DeliveryProblem) -> NotificationsBannerContent? {
        guard case .notificationsNotAuthorized(let authorization) = problem, let fix = BannerContent.button(for: problem) else {
            return nil
        }
        let asking = authorization == .notDetermined
        let text = switch authorization {
        case .notDetermined: L10n.healthAllowNotifications()
        case .alertsOff: L10n.healthAlertsOff()
        case .denied, .authorized: L10n.healthNotificationsOff()
        }
        let action = asking ? text : L10n.menuSettings()
        return NotificationsBannerContent(
            sentence: asking ? BannerCopy.notificationsBannerAsk : BannerCopy.notificationsBannerOff,
            link: asking ? BannerCopy.notificationsBannerLink : L10n.healthOpenNotificationSettings(), fix: fix, glyph: "\u{1F514}",
            sidebarLine: HealthLine(
                glyph: .notifications, text: text, button: (action, .fix(fix)), dismissal: .delivery(problem),
                help: asking ? BannerCopy.notificationsBannerAsk : BannerCopy.delivery(problem)),
            shortSentence: nil)
    }
}
