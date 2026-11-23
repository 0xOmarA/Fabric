internal import FabricAccount
package import FabricCore
package import Foundation
internal import FabricNotify
package import FabricPresentation
package import FabricRuntime

/// What a banner's one button does (ES 1.8.11): the fix the banner names, as a value the app role carries out
/// through PN's platform API, so a banner never opens a pane by itself and a test sees exactly which fix it offers.
nonisolated package enum BannerButton: Sendable, Equatable {
    /// Opens System Settings at Login Items, where the user approves the background item.
    case openLoginItems
    /// Asks for Fabric's one notification permission (never asked yet, or reset).
    case requestNotificationPermission
    /// Opens Fabric's own page in System Settings, Notifications (denied, or alerts switched off).
    case openNotificationPermissionSettings
    /// Opens a pane of Fabric's own Settings window.
    case showSettings(SettingsPane)
    /// Signs in again as the same user and device.
    case reauthenticate
    /// Opens the sheet of a retired session.
    case reviewRetiredSession
    /// Opens the administrator contact a server sent (`admin_contact`), only ever a `mailto:` or `https:` URI
    /// (DESIGN.md 3.20.5).
    case contactAdministrator(URL)
    /// Opens the server notices conversation at the notice (3.20.5's Show Notice).
    case showNotice(room: RoomId, event: EventId)
    /// Starts verifying this Mac as Privacy & Security's This Mac row does: with another device, or with the recovery key.
    case verifyThisMac
    /// Opens Privacy & Security's Set Up Recovery sheet.
    case setUpRecovery
    /// Shows, in Privacy & Security, the recovery key this Mac keeps until the person confirms they saved it.
    case showRecoveryKey
    /// Restore from Recovery Key…: Settings › Privacy & Security's Enter Recovery Key sheet, which brings the key
    /// backup's key here.
    case restoreFromRecoveryKey
    /// Continue…: answers the password or single sign-on the identity's setup waits for, as This Mac's row does.
    case continueIdentitySetup
    /// Retries the failed preparation of one forward in the shown account.
    case retryForward(UUID)
}

/// How loudly a banner speaks.
nonisolated package enum BannerSeverity: Sendable, Equatable {
    /// The user can or should do something, or data is at risk.
    case attention
    /// Fabric waits by itself; the banner only says so.
    case waiting
}

/// A banner as it is drawn: the health fact, how loud it is, and the one button it offers.
///
/// The mapping from `HealthBanner` is exhaustive, so a new problem cannot appear without a decision here about
/// its button and its severity, and it is checked against `HealthBanner.action` (the design's one action per
/// banner) by `bannerButtonsAgreeWithTheDesignedActions`. `DeliveryHealth.catchingUp` is not a banner at all:
/// `BannerCopy.catchUpLine` renders it as progress (R2-PERFORMANCE-12).
///
/// ```swift
/// let content = BannerContent(.delivery(.loginItemNeedsApproval))
/// // content.button == .openLoginItems
/// ```
nonisolated package struct BannerContent: Sendable, Equatable {
    /// The fact shown.
    package let banner: HealthBanner
    /// How loudly it speaks.
    package let severity: BannerSeverity
    /// The one fix, when there is one.
    package let button: BannerButton?

    /// The content of `banner`.
    package init(_ banner: HealthBanner) {
        self.banner = banner
        switch banner {
        case .storage:
            severity = .attention
            button = .showSettings(.storage)
        case .session(let session):
            severity = .attention
            button = Self.button(for: session)
        case .delivery(let problem):
            severity = Self.severity(of: problem)
            button = Self.button(for: problem)
        case .offline, .ownershipBlocked, .sealingKeyWaiting, .openingAccount:
            severity = .waiting
            button = nil
        case .identityChanged:
            severity = .attention
            button = .showSettings(.privacyAndSecurity)
        case .thisMacUnverified:
            severity = .attention
            button = .verifyThisMac
        case .identitySetupNeedsYou:
            severity = .attention
            button = .continueIdentitySetup
        case .recoveryNotSetUp:
            severity = .attention
            button = .setUpRecovery
        case .recoveryKeyNotSaved:
            severity = .attention
            button = .showRecoveryKey
        case .backupKeyNotHere:
            severity = .attention
            button = .restoreFromRecoveryKey
        case .changeNotSaved:
            severity = .attention
            button = nil
        case .forwardFailure(let notice):
            severity = .attention
            button = notice.offersRetry ? .retryForward(notice.id) : nil
        }
    }

    /// The fix of a session that needs the user.
    private static func button(for session: SessionPresentation) -> BannerButton? {
        switch session {
        case .softLoggedOut: .reauthenticate
        case .deviceRevoked, .retired: .reviewRetiredSession
        case .active, .credentialsUnavailable, .restricted, .signingOut, .signingIn, .unsupportedStage: nil
        }
    }

    /// The fix of a delivery problem, which opens the right System Settings pane through PN's platform API.
    package static func button(for problem: DeliveryProblem) -> BannerButton? {
        switch problem {
        case .loginItemNeedsApproval: .openLoginItems
        case .agentNotRunning: .showSettings(.notifications)
        case .notificationsNotAuthorized(.notDetermined): .requestNotificationPermission
        case .notificationsNotAuthorized(.authorized), .notificationsNotAuthorized(.alertsOff), .notificationsNotAuthorized(.denied):
            .openNotificationPermissionSettings
        case .sessionEnded: .reauthenticate
        case .storageUnavailable, .storeIntegrity: .showSettings(.storage)
        case .agentOutdated, .sealingKeyUnavailable, .syncStalled, .catchUpKeepsFailing, .serverResponsesUnreadable, .resourceLimited,
            .ownershipUnavailable, .posterStalled:
            nil
        }
    }

    /// Whether a delivery problem resolves by itself or needs the user.
    private static func severity(of problem: DeliveryProblem) -> BannerSeverity {
        switch problem {
        case .agentOutdated, .sealingKeyUnavailable, .ownershipUnavailable: .waiting
        case .loginItemNeedsApproval, .agentNotRunning, .notificationsNotAuthorized, .sessionEnded, .storageUnavailable, .storeIntegrity,
            .syncStalled, .catchUpKeepsFailing, .serverResponsesUnreadable, .resourceLimited, .posterStalled:
            .attention
        }
    }
}
