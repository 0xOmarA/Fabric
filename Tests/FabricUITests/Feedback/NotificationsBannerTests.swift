internal import AppKit
internal import FabricNotify
internal import FabricPresentation
internal import FabricRuntime
internal import FabricUI
internal import Testing

/// Exercises each notification and security reminder in the production foot band and its sidebar fallback.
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
            case .permission: (.delivery(.notificationsNotAuthorized(.notDetermined)), .requestNotificationPermission, false)
            case .denied: (.delivery(.notificationsNotAuthorized(.denied)), .openNotificationPermissionSettings, false)
            case .alertsOff: (.delivery(.notificationsNotAuthorized(.alertsOff)), .openNotificationPermissionSettings, false)
            case .authorized: (.delivery(.notificationsNotAuthorized(.authorized)), .openNotificationPermissionSettings, false)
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
            case .permission, .denied, .alertsOff, .authorized: ("Notifications are off for Fabric", "Turn On…")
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

        // Act
        let sidebar = HealthLine.of(expected.fact, wording: wording)
        let fallback = content.sidebarLine

        // Assert
        #expect(content.fix == expected.fix)
        #expect(sidebar == fallback)
        #expect(sidebar.text == (permission?.text ?? content.sentence))
        #expect(sidebar.button?.title == (permission?.link ?? content.link))
        #expect(sidebar.button?.action == .fix(expected.fix))
        #expect(sidebar.dismissal == (expected.dismissibleSidebar ? expected.fact : nil))
        #expect(content.glyph == (permission == nil ? "\u{1F512}" : "\u{1F514}"))
    }

    /// Catches a vanished remedy, overlapping click targets, shortened VoiceOver copy or a wrong contrast fill.
    @Test(arguments: Reminder.allCases, DesignAppearance.allCases)
    func galleryKeepsEveryRemedyReachable(_ reminder: Reminder, _ appearance: DesignAppearance) throws {
        // Arrange
        let content = try #require(NotificationsBannerContent.of(reminder.expected.fact))
        let options = DisplayOptionsSource.fixed(DisplayOptions(contrast: ContrastSetting(appearance)))
        let banner = NotificationsBannerView(content: content, options: options) {} close: {}
        banner.appearance = NSAppearance(named: appearance.isDark ? .darkAqua : .aqua)
        let expectedFill: Int = switch appearance {
        case .light: 0xE4F8FF
        case .dark: 0x014D77
        case .highContrastLight: 0xD2F1FF
        case .highContrastDark: 0x003D60
        }
        let widths: [CGFloat] = [ShellWindow.minimumSize.width - FabricMetric[.railWidth], 696, 1_368]

        // Act
        banner.viewDidChangeEffectiveAppearance()
        let frames = widths.map { width in
            banner.setFrameSize(NSSize(width: width, height: NotificationsBannerView.height))
            banner.layoutSubtreeIfNeeded()
            return (bounds: banner.bounds, link: banner.link.frame, close: banner.close.frame)
        }
        let fill = banner.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }.flatMap { $0.usingColorSpace(.sRGB) }

        // Assert
        #expect(HealthSurfacesTests.hex(try #require(fill)) == expectedFill)
        #expect(banner.linkUnderlined == appearance.isDark)
        #expect(banner.accessibilityLabel() == content.sentence)
        #expect(banner.link.accessibilityRole() == .link)
        #expect(banner.close.accessibilityLabel() == "Close")
        #expect(banner.link.keyEquivalent.isEmpty && banner.close.keyEquivalent.isEmpty)
        #expect(banner.link.acceptsFirstMouse(for: nil))
        #expect(banner.link.isEnabled && banner.close.isEnabled)
        for frame in frames {
            #expect(frame.bounds.height == 48)
            #expect(frame.bounds.maxX - frame.close.midX == 20)
            #expect(frame.close.size == NSSize(width: 28, height: 28))
            #expect(frame.bounds.contains(frame.close) && frame.bounds.contains(frame.link))
            #expect(frame.link.width > 0 && frame.link.maxX <= frame.close.minX - 8)
        }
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
