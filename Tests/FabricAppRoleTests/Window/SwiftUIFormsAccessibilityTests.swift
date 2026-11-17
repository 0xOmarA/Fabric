import AppKit
import CoreImage
import FabricAppRole
import FabricMedia
import FabricPlatform
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The SwiftUI forms (every Settings pane, and the sheets inside Settings that show without an account change) as an
/// assistive client reads them, in the production composition and in the suite that always runs. `AccessibilityAudit`
/// leaves SwiftUI's hosting views out because SwiftUI builds their elements only once a client is there, and the XCUI
/// suite meant to cover them (`swiftUIFormsPassAccessibilityAudit`) launches on screen and never runs. Here the test
/// announces a client the way VoiceOver does (`AXEnhancedUserInterface` on the application, as the real-app checks'
/// in-app driver does, `SuiteDriverCommands.announceClient`), waits until every hosting view of the Settings window has
/// built its tree, and walks it with the requests AppKit hands a client (`AccessibilityElement`): every control a
/// person operates has a role and something VoiceOver reads (its title, description, value or placeholder), and each
/// pane's SwiftUI content was reached.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SwiftUIFormsAccessibilityTests {
    /// The roles a person operates, as a client reads them.
    static let operated: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea", "AXSlider", "AXLink",
        "AXComboBox", "AXIncrementor", "AXDisclosureTriangle", "AXSwitch", "AXToggle", "AXSegmentedControl",
    ]
    /// The window's own buttons, which the system draws and names (a scroller's parts too, `AccessibilityAudit.isSystemPart`).
    static let windowButtons: Set<String> = ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"]

    /// Every Settings pane: its SwiftUI content is built for the client and walked, and no control in it reads as
    /// nothing.
    @Test func everySettingsPaneReadsItsControlsToAClient() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let panes: [SettingsPane] = [
            .account(open.account.key, tab: .accountInformation), .account(open.account.key, tab: .devices), .notifications, .appearance,
            .messagesAndMedia, .calls, .privacyAndSecurity, .agents(request: nil), .storage, .advanced,
        ]
        let application = try #require(AccessibilityElement(NSApplication.shared))
        var findings: [String] = []
        var reached: [String: Int] = [:]
        var unbuilt: [String] = []

        // Act
        let announced = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        for pane in panes {
            open.window.openSettings(pane)
            _ = await open.scene.rest()
            let window = try #require(open.window.settings?.window)
            window.layoutIfNeeded()
            if !(await Self.treesBuilt(in: window)) {
                unbuilt.append("\(pane)")
            }
            let read = Self.unread(in: window)
            findings += read.findings.map { "\(pane): \($0)" }
            reached["\(pane)"] = read.hosted
        }
        await open.close()

        // Assert
        #expect(announced)
        #expect(unbuilt.isEmpty, "SwiftUI built no tree for \(unbuilt)")
        #expect(reached.count == panes.count && reached.values.allSatisfy { $0 > 0 }, "\(reached)")
        #expect(findings.isEmpty, "\(findings.joined(separator: "\n"))")
    }

    /// The audit finds a planted mistake: a SwiftUI button whose only content is an unnamed image, hosted in a window,
    /// reads as nothing to a client and is found; the same button named is not.
    @Test func theClientWalkFindsAnUnnamedSwiftUIControl() async throws {
        // Arrange
        let application = try #require(AccessibilityElement(NSApplication.shared))
        let window = { (named: Bool) -> NSWindow in
            let image = Image(nsImage: NSImage(size: NSSize(width: 12, height: 12)))
            let button = Button {} label: { named ? AnyView(image.accessibilityLabel("Remove")) : AnyView(image) }.buttonStyle(.plain)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: button.frame(width: 200, height: 100))
            window.layoutIfNeeded()
            return window
        }
        let unnamed = window(false)
        let named = window(true)

        // Act
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        let built = (await Self.treesBuilt(in: unnamed), await Self.treesBuilt(in: named))
        let found = (Self.unread(in: unnamed), Self.unread(in: named))
        unnamed.close()
        named.close()

        // Assert
        #expect(built == (true, true))
        #expect(found.0.findings.count == 1 && found.0.hosted > 0, "\(found.0)")
        #expect(found.1.findings.isEmpty && found.1.hosted > 0, "\(found.1)")
    }

    /// The Photo sheet's picture, as a client reads it, offers Move Up, Move Down, Move Left and Move Right besides its
    /// adjust (zoom): Move Left twice then Save sends a crop moved from the centred one, as two presses of ← do.
    @Test func thePhotoCanBeMovedByVoiceOverActions() async throws {
        // Arrange
        let application = try #require(AccessibilityElement(NSApplication.shared))
        let rect = CGRect(x: 0, y: 0, width: 40, height: 20)
        let image = try #require(CIContext().createCGImage(CIImage(color: .red).cropped(to: rect), from: rect))
        let draft = ProfilePhotoDraft(file: URL(filePath: "/picked/photo.png"), image: image)
        var performed: [AccountFormAction] = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ProfilePhotoSheet(draft: draft) { performed.append($0) })
        window.layoutIfNeeded()
        _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: true))
        defer { _ = application.set("AXEnhancedUserInterface", to: NSNumber(value: false)) }
        let built = await Self.treesBuilt(in: window)
        let found = Self.find(in: window) { $0.label == AccountFormCopy.photoPosition }
        let save = Self.find(in: window) { $0.role == "AXButton" && ($0.title == AccountFormCopy.save || $0.label == AccountFormCopy.save) }
        let moves = [AccountFormCopy.photoMoveUp, AccountFormCopy.photoMoveDown, AccountFormCopy.photoMoveLeft, AccountFormCopy.photoMoveRight]

        // Act
        let offered = moves.map { name in found?.actions.contains { $0 == name || $0.hasPrefix("Name:\(name)\n") } ?? false }
        let left = found?.actions.first { $0 == AccountFormCopy.photoMoveLeft || $0.hasPrefix("Name:\(AccountFormCopy.photoMoveLeft)\n") }
        let movedOnce = left.map { found?.perform($0) ?? false } ?? false
        await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { resumed.resume() } }
        let movedTwice = left.map { found?.perform($0) ?? false } ?? false
        await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { resumed.resume() } }
        let saved = save?.perform("AXPress") ?? false
        await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { resumed.resume() } }
        window.close()

        // Assert
        let centred = ProfilePhotoFrame(pixels: CGSize(width: 40, height: 20)).crop
        #expect(built && found != nil && save != nil)
        #expect(offered == [true, true, true, true], "\(found?.actions ?? [])")
        #expect(movedOnce && movedTwice && saved)
        guard case .savePhoto(let crop)? = performed.last else {
            Issue.record("no crop was saved: \(performed)")
            return
        }
        #expect(crop.x > centred.x && crop.y == centred.y, "\(crop) from \(centred)")
    }

    /// The first element of `window`, as a client walks it, that `matches`.
    static func find(in window: NSWindow, _ matches: (AccessibilityElement) -> Bool) -> AccessibilityElement? {
        guard let root = AccessibilityElement(window) else {
            return nil
        }
        var found: AccessibilityElement?
        SuiteDriverCommands.walk([root], depth: 40) { node in
            if matches(node.element) {
                found = node.element
                return false
            }
            return true
        }
        return found
    }

    /// Whether every SwiftUI hosting view of `window` built its tree within 200 turns of the main queue (a hosting view
    /// lists no children until it has).
    static func treesBuilt(in window: NSWindow) async -> Bool {
        for _ in 0..<200 {
            let hosting = hostingViews(in: window.contentView)
            if hosting.allSatisfy({ !(AccessibilityElement($0)?.declaredChildren.isEmpty ?? true) }) {
                return true
            }
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { resumed.resume() }
            }
        }
        return false
    }

    /// The SwiftUI hosting views below `view`, itself included.
    static func hostingViews(in view: NSView?) -> [NSView] {
        guard let view else {
            return []
        }
        return (view.className.contains("NSHostingView") ? [view] : []) + view.subviews.flatMap { hostingViews(in: $0) }
    }

    /// The controls of `window` a client reaches that read as nothing, by path and role, and how many elements SwiftUI
    /// gave the client.
    static func unread(in window: NSWindow) -> (findings: [String], hosted: Int) {
        guard let root = AccessibilityElement(window) else {
            return (["no window element"], 0)
        }
        var findings: [String] = []
        var hosted = 0
        SuiteDriverCommands.walk([root], depth: 40) { node in
            let element = node.element
            if element.object.className.contains("SwiftUI") {
                hosted += 1
            }
            let spoken = [element.title, element.label, element.value, element.placeholder].contains { !$0.isEmpty }
            let system = windowButtons.contains(element.subrole) || AccessibilityAudit.isSystemPart(named: element.object.className)
            if operated.contains(element.role), !system, !spoken {
                findings.append("\(node.path) \(element.role) \(element.object.className)")
            }
            return true
        }
        return (findings, hosted)
    }
}
