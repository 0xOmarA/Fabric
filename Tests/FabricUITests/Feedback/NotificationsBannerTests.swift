internal import AppKit
internal import FabricNotify
internal import FabricPresentation
internal import FabricRuntime
internal import FabricUI
internal import Testing

/// Checks the account projection and the window foot band’s live control adapters.
@MainActor
struct NotificationsBannerTests {
    /// The supported account facts, including each notification permission state.
    enum Reminder: CaseIterable, Sendable {
        /// The prompt has never been shown.
        case permission
        /// Notifications were declined.
        case denied
        /// Notifications are enabled with alerts off.
        case alertsOff
        /// The platform reported authorization with no notification delivery.
        case authorized
        /// The Mac has not been verified.
        case verification
        /// Identity setup is waiting for the user.
        case identitySetup
        /// The account has no recovery setup.
        case recoverySetup
        /// The recovery key has not been saved.
        case recoveryKey
        /// This Mac lacks the key to the server backup.
        case backup

        /// The supplied fact and the single remedy this placement must offer.
        var expected: (fact: HealthBanner, fix: BannerButton, dismissibleSidebar: Bool) {
            switch self {
            case .permission: (.delivery(.notificationsNotAuthorized(.notDetermined)), .requestNotificationPermission, true)
            case .denied: (.delivery(.notificationsNotAuthorized(.denied)), .openNotificationPermissionSettings, true)
            case .alertsOff: (.delivery(.notificationsNotAuthorized(.alertsOff)), .openNotificationPermissionSettings, true)
            case .authorized: (.delivery(.notificationsNotAuthorized(.authorized)), .openNotificationPermissionSettings, true)
            case .verification: (.thisMacUnverified, .verifyThisMac, true)
            case .identitySetup: (.identitySetupNeedsYou, .continueIdentitySetup, false)
            case .recoverySetup: (.recoveryNotSetUp, .setUpRecovery, false)
            case .recoveryKey: (.recoveryKeyNotSaved, .showRecoveryKey, false)
            case .backup: (.backupKeyNotHere, .restoreFromRecoveryKey, true)
            }
        }

        /// The optional shorter copy used for notification permission in the sidebar.
        var compactPermissionCopy: (text: String, link: String)? {
            switch self {
            case .permission: ("Fabric needs your permission to show notifications.", "Allow notifications…")
            case .denied, .alertsOff, .authorized: ("Notifications are off for Fabric.", "Open Notification Settings…")
            case .verification, .identitySetup, .recoverySetup, .recoveryKey, .backup: nil
            }
        }
    }

    /// Catches the wrong destination, wording or dismissal when a higher-ranked reminder takes the window foot.
    @Test(arguments: Reminder.allCases)
    func reminderKeepsItsRemedyAndDismissalInTheSidebar(_ reminder: Reminder) throws {
        // Arrange
        let expected = reminder.expected
        let wording = HealthWording(server: "example.org", user: "@you:example.org")
        let content = try #require(NotificationsBannerContent.of(expected.fact))
        let permission = reminder.compactPermissionCopy
        let text = switch reminder {
        case .recoverySetup: "No recovery key. Losing devices risks losing encrypted messages."
        default: permission?.text ?? content.sentence
        }

        // Act
        let sidebar = HealthLine.of(expected.fact, wording: wording)
        let fallback = content.sidebarLine

        // Assert
        #expect(content.fix == expected.fix)
        #expect(sidebar == fallback)
        #expect(sidebar.text == text)
        #expect(sidebar.button?.title == (permission?.link ?? content.link))
        #expect(sidebar.button?.action == .fix(expected.fix))
        #expect(sidebar.dismissal == (expected.dismissibleSidebar ? expected.fact : nil))
        #expect(content.glyph == (permission == nil ? "\u{1F512}" : "\u{1F514}"))
    }

    /// "This Mac isn't verified" along the window's foot (the critic's A129, seen at a 760 pt window): where its full
    /// sentence fits it shows whole; where it does not, the short sentence shows whole, never a sentence cut before what it
    /// says about sending.
    @Test func theUnverifiedMacBandShowsAWholeSentenceAtEveryWidth() throws {
        // Arrange
        let content = try #require(NotificationsBannerContent.of(.thisMacUnverified))
        let banner = NotificationsBannerView(content: content, options: DisplayOptionsSource.fixed(.standard)) {} close: {}
        banner.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1680, height: 48), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = banner
        defer { window.close() }

        // Act
        let shown = [1680, 1180, 760].map { width -> String in
            window.setContentSize(NSSize(width: CGFloat(width) - 130, height: 48))
            banner.layoutSubtreeIfNeeded()
            return banner.sentence.stringValue
        }

        // Assert
        #expect(shown[0] == content.sentence)
        #expect(shown.allSatisfy { !$0.hasSuffix("…") }, "\(shown)")
        #expect(shown[2] == "This Mac isn't verified, so some people won't see what you send.")
    }

    /// Catches a banner or action retaining standard contrast when the option changes after the view is mounted.
    @Test func mountedBannerFollowsContrastChanges() throws {
        // Arrange
        let content = try #require(NotificationsBannerContent.of(.backupKeyNotHere))
        let options = DisplayOptionsSource.fixed(.standard)
        let banner = NotificationsBannerView(content: content, options: options) {} close: {}
        banner.appearance = NSAppearance(named: .aqua)
        let frame = NSRect(x: 0, y: 0, width: 700, height: 48)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = banner
        defer { window.close() }

        // Act
        let ordinary = banner.layer?.backgroundColor
        options.set(DisplayOptions(contrast: .increased))
        let increased = banner.layer?.backgroundColor
        let ink = banner.close.contentTintColor?.usingColorSpace(.sRGB)

        // Assert
        #expect(ordinary != increased)
        #expect(HealthSurfacesTests.hex(try #require(ink)) == 0x000000)
        #expect(banner.link.contrast == .increased)
    }
}
