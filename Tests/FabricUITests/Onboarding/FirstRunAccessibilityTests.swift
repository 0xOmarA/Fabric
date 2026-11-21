import AppKit
import FabricPlatform
import FabricStrings
import Testing

@testable import FabricUI

/// First run's pages after sign-in (DESIGN.md 3.22.14, 3.23, 3.32.4) as an assistive client reads them: the app is told a
/// screen reader is there (`AXEnhancedUserInterface`, as VoiceOver sets it) and each page and stage is walked with the
/// requests AppKit hands a client. Every control reads something and is a stop of the page's own Tab order; each page's
/// title is a heading that reads its kicker after it; and as the pages move on, VoiceOver is told each new page's title
/// and each notice that appears, since the button that was pressed is gone.
@MainActor
@Suite(.serialized)
struct FirstRunAccessibilityTests {
    /// The roles a person operates, as a client reads them.
    static let operated: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea", "AXSlider", "AXLink",
        "AXComboBox",
    ]

    /// Every page and stage of the two plans (with recovery: Verify This Mac, waiting for the other device, the recovery
    /// key page, a refused key, Get Notified, its Login Items half, Done; without: Keep Your Messages Safe offering,
    /// making and showing the key, and failing): no control reads as nothing or is left out of the Tab order, every page
    /// reads its title as a heading with the kicker after it and no kicker on its own, and each new title and notice is
    /// announced once, at medium priority, in order.
    @Test func everyPageIsReadAndAnnouncedAsItComes() async throws {
        // Arrange
        let application = try #require(AccessibilityElement(NSApplication.shared))
        let withRecovery = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let withoutRecovery = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        var findings: [String] = []
        var headings: [String] = []
        var announced: [String] = []
        var priorities: Set<VoiceOverPriority> = []

        // Act
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        let first = Self.host(withRecovery)
        let read = { (name: String, host: Host) in
            let page = Self.read(host)
            findings += page.findings.map { "\(name): \($0)" }
            headings.append(page.heading)
        }
        read("verify", first)
        first.controller.perform(.verifyWithAnotherDevice)
        read("waiting", first)
        first.controller.verificationHandedOver()
        first.controller.perform(.verifyWithRecoveryKey)
        read("recovery key", first)
        first.controller.pageView.field(.recoveryKey)?.stringValue = "EsTc abcd"
        first.controller.pageView.onEdit(.recoveryKey, "EsTc abcd")
        first.controller.perform(.submitRecoveryKey)
        first.controller.recoveryRefused("That key doesn't unlock this account.")
        read("refused key", first)
        first.controller.thisMacVerified()
        read("notify", first)
        first.controller.perform(.turnOnNotifications)
        first.controller.notificationPermissionAnswered(.declined)
        read("login items", first)
        first.controller.perform(.skipStep)
        read("done", first)
        announced += first.poster.announcements
        priorities.formUnion(first.poster.priorities)
        first.window.close()
        let second = Self.host(withoutRecovery)
        second.controller.perform(.skipStep)
        let skipsKeepSafe = second.controller.step
        second.window.close()
        let third = Self.host(withoutRecovery)
        third.controller.thisMacVerified()
        read("keep safe", third)
        third.controller.perform(.makeRecoveryKey)
        read("making key", third)
        third.controller.recoveryKeyMade("EsTc abcd efgh ijkl")
        read("key shown", third)
        let shownAnnouncements = third.poster.announcements
        third.controller.recoveryKeyFailed()
        read("key failed", third)
        announced += third.poster.announcements
        priorities.formUnion(third.poster.priorities)
        third.window.close()

        // Assert
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
        let verify = "\(SetupCopy.verifyTitle), Step 1 of 2"
        let recovery = "\(L10n.firstRunRecoveryTitle()), Step 1 of 2"
        let notify = "\(SetupCopy.notifyTitle), Step 2 of 2"
        let background = "\(SetupCopy.loginItemsTitle), Step 2 of 2"
        let keepSafe = "\(SetupCopy.keepSafeTitle), Step 2 of 3"
        #expect(headings == [verify, verify, recovery, recovery, notify, background, SetupCopy.doneTitle, keepSafe, keepSafe, keepSafe, keepSafe])
        #expect(skipsKeepSafe == .notify)
        #expect(first.poster.announcements == [
            L10n.firstRunVerifyWaiting(), recovery, L10n.firstRunRecoveryChecking(), "That key doesn't unlock this account.", notify, SetupCopy.awaitingNotificationPermission, background, SetupCopy.notificationPermissionDeclined, SetupCopy.doneTitle,
        ], "\(first.poster.announcements)")
        #expect(shownAnnouncements.first == keepSafe && shownAnnouncements.contains(L10n.firstRunMakingKey()), "\(shownAnnouncements)")
        #expect(announced.contains(L10n.firstRunKeyFailed()), "\(announced)")
        #expect(priorities == [.medium])
    }

    /// The walk's own check finds a planted mistake: a page whose only button reads nothing.
    @Test func theWalkFindsAnUnnamedButton() {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let button = NSButton(image: NSImage(size: NSSize(width: 12, height: 12)), target: nil, action: nil)
        button.frame = NSRect(x: 20, y: 20, width: 40, height: 40)
        window.contentView?.addSubview(button)

        // Act
        let found = Self.unread(in: window)
        window.close()

        // Assert
        #expect(found.count == 1, "\(found)")
    }

    /// A first-run controller of `plan` in a window, its announcements recorded while VoiceOver runs.
    struct Host {
        let controller: FirstRunController
        let window: NSWindow
        let poster: RecordingPoster
    }

    /// Hosts first run of `plan` in a window the size of the sign-in window, kept off screen.
    static func host(_ plan: FirstRunPlan) -> Host {
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let poster = RecordingPoster()
        controller.pageView.poster = poster
        controller.pageView.screenReader = RunningScreenReader()
        controller.pageView.keyboardNavigation = { true }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SetupPageView.contentSize), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.layoutIfNeeded()
        return Host(controller: controller, window: window, poster: poster)
    }

    /// What a client reads of the page shown in `host`: the controls that read as nothing or that the page's Tab order
    /// leaves out, a static text that reads as nothing, a kicker read on its own, and the heading's words (empty with
    /// no heading, or the headings joined when there are several).
    static func read(_ host: Host) -> (findings: [String], heading: String) {
        host.window.layoutIfNeeded()
        var findings = unread(in: host.window)
        var headings: [String] = []
        let stops = host.controller.pageView.keyViewOrder
        let order = Set(stops.map(ObjectIdentifier.init) + stops.compactMap { ($0 as? NSControl)?.cell }.map(ObjectIdentifier.init))
        guard let root = AccessibilityElement(host.window) else {
            return (["no window element"], "")
        }
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            let words = [element.title, element.label, element.value].first { !$0.isEmpty } ?? ""
            if element.role == "AXHeading" {
                headings.append(element.label.isEmpty ? element.value : element.label)
            }
            if element.role == "AXStaticText", words.hasPrefix("Step "), !words.contains(",") {
                findings.append("\(node.path) the kicker \"\(words)\" reads on its own")
            }
            if operated.contains(element.role), !order.contains(ObjectIdentifier(element.object)), !isWindowPart(element) {
                findings.append("\(node.path) \(element.role) \"\(words)\" is not in the page's Tab order")
            }
            return true
        }
        return (findings, headings.joined(separator: " | "))
    }

    /// The controls of `window` a client reaches that read as nothing, by path and role.
    static func unread(in window: NSWindow) -> [String] {
        guard let root = AccessibilityElement(window) else {
            return ["no window element"]
        }
        var found: [String] = []
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            let spoken = [element.title, element.label, element.value, element.placeholder].contains { !$0.isEmpty }
            if operated.contains(element.role), !isWindowPart(element), !spoken {
                found.append("\(node.path) \(element.role) \(element.object.className) reads as nothing")
            }
            return true
        }
        return found
    }

    /// Whether `element` is one of the window's own buttons or a part the system draws and names.
    static func isWindowPart(_ element: AccessibilityElement) -> Bool {
        ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(element.subrole)
            || AccessibilityAudit.isSystemPart(named: element.object.className)
    }
}
