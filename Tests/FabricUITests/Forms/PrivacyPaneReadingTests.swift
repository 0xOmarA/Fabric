import AppKit
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestTime
import SwiftUI
import Testing

@testable import FabricUI

/// Privacy & Security as a person reads it (DESIGN 3.24.6, 3.14.11): a blocked list that could not be read says so once,
/// and Verify This Mac asks how before anything reaches the account's other devices (C-77, C-231).
@MainActor
struct PrivacyPaneReadingTests {
    /// The account.
    static func account() throws -> SettingsAccount {
        SettingsAccount(key: try AccountKey(String(repeating: "b", count: 32)), userId: try UserId("@ava:example.org"), displayName: nil, access: .member)
    }

    /// A blocked list that could not be read says so once, in its card, with Try Again under it, which reads it again
    /// (C-77).
    @Test func anUnreadableBlockedListSaysSoOnce() async throws {
        // Arrange
        var performed: [PrivacyAction] = []
        let facts = PrivacyFacts(account: try Self.account(), server: "example.org", allowInvitations: nil, blocked: .failed, sharingPolicy: nil)
        let model = PrivacyPaneModel(facts: facts, security: nil, securityActions: nil) { performed.append($0) }
        let pane = await Hosted(PrivacyPane(model: model, accountPicker: nil, chooser: PanelFileChooser(), avatars: nil, presentTransfer: nil))
        let labels = await pane.labels { $0.contains(PrivacyCopy.blockedUnreadable) }

        // Act
        let pressed = pane.press(AccountFormCopy.tryAgain)
        pane.close()

        // Assert
        #expect(labels.filter { $0 == PrivacyCopy.blockedUnreadable }.count == 1, "\(labels)")
        #expect(pressed)
        #expect(performed == [.readBlocked])
    }

    /// Verify This Mac offers only the ways that can work and passes on what the person chose: with another device and the
    /// recovery key both rows, with the device alone only Use Another Device; Reset Identity… always (C-231).
    @Test(arguments: [false, true])
    func verifyThisMacOffersTheWaysThatCanWork(recoveryKey: Bool) async {
        // Arrange
        var chosen: [VerifyThisMacChoice] = []
        let sheet = VerifyThisMacSheet(choices: VerifyThisMacChoices(anotherDevice: true, recoveryKey: recoveryKey), close: {}) { chosen.append($0) }
        let hosted = await Hosted(sheet)
        let labels = await hosted.labels { $0.contains(SetupCopy.useAnotherDevice) }

        // Act
        let pressed = hosted.press(SetupCopy.useAnotherDevice)
        hosted.close()

        // Assert
        #expect(labels.contains(VerifyThisMacCopy.title), "\(labels)")
        #expect(labels.contains(SetupCopy.useRecoveryKey) == recoveryKey, "\(labels)")
        #expect(labels.contains(SecurityCopy.resetIdentity), "\(labels)")
        #expect(pressed)
        #expect(chosen == [.anotherDevice])
    }
}

/// A recovery key the account's storage refuses stays in Enter Recovery Key's sheet, which says why under the field
/// and keeps what was typed, and the pane's strip is cleared rather than covering the encryption card (C-232).
@MainActor
struct RefusedKeyEntryTests {
    /// Continue with a key the storage refuses: the sheet stays, says why, and the strip goes back to rest.
    @Test func aRefusedRecoveryKeyStaysInItsSheet() async throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let gateway = ScriptedSecurityGateway(returning: .refused(.recoveryInputWrong))
        let actions = SecurityActionModel(
            account: try AccountKey(String(repeating: "c", count: 32)), gateway: gateway, stages: UIAStageModel(time: time), time: time)
        var closed = 0
        let sheet = await Hosted(SecurityInputSheetView(sheet: .enterRecovery, actions: actions, chooser: PanelFileChooser()) { closed += 1 })
        _ = await sheet.labels { $0.contains(SecurityCopy.confirm) }
        let refusal = SecurityCopy.result(.refused(.recoveryInputWrong))

        // Act
        let typed = sheet.setSecureField(to: "correct horse battery staple")
        _ = await sheet.labels { _ in sheet.enabled(SecurityCopy.confirm) }
        let pressed = sheet.press(SecurityCopy.confirm)
        await actions.settled()
        let labels = await sheet.labels { $0.contains(refusal) }
        sheet.close()

        // Assert
        #expect(typed && pressed)
        #expect(gateway.calls.count == 1)
        #expect(closed == 0)
        #expect(labels.contains(refusal), "\(labels)")
        #expect(actions.state == .idle)
    }
}

/// Enter Recovery Key's field says what it takes while empty (DESIGN 3.14.11, C-234).
@MainActor
struct RecoveryKeyFieldTests {
    /// The empty secure field shows "Recovery key or passphrase".
    @Test func theRecoveryKeyFieldSaysWhatItTakes() async throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let actions = SecurityActionModel(
            account: try AccountKey(String(repeating: "d", count: 32)), gateway: ScriptedSecurityGateway(returning: .cancelledByUser),
            stages: UIAStageModel(time: time), time: time)
        let sheet = await Hosted(SecurityInputSheetView(sheet: .enterRecovery, actions: actions, chooser: PanelFileChooser()) {})

        // Act
        let fields = Self.views(under: sheet.host).compactMap { $0 as? NSSecureTextField }
        sheet.close()

        // Assert
        #expect(fields.count == 1)
        #expect(fields.first?.placeholderAttributedString?.string == SecurityCopy.recoveryKeyPlaceholder)
    }

    /// Every view under `root`, depth first.
    private static func views(under root: NSView) -> [NSView] {
        root.subviews.flatMap { [$0] + views(under: $0) }
    }
}

/// The recovery key's last-group field shows its label above it, not only as its spoken name (C-236: an empty box under
/// Copy and Save to File… said nothing of what to type).
@MainActor
struct RecoveryKeyLastGroupLabelTests {
    /// The label is drawn as text beside the field it names.
    @Test func theLastGroupFieldShowsItsLabel() async throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let actions = SecurityActionModel(
            account: try AccountKey(String(repeating: "e", count: 32)), gateway: ScriptedSecurityGateway(returning: .cancelledByUser),
            stages: UIAStageModel(time: time), time: time)
        let strip = await Hosted(RecoveryKeyConfirmation(key: "EsTc WjQa Rz8p 4kMb", actions: actions))

        // Act
        let texts = await strip.staticTexts { $0.contains(SecurityCopy.recoveryKeyLastGroup) }
        strip.close()

        // Assert
        #expect(texts.contains(SecurityCopy.recoveryKeyLastGroup), "\(texts)")
    }
}

/// A view hosted in a window of its own that is never shown, read as VoiceOver reads it.
@MainActor
private struct Hosted {
    /// The window.
    let window: NSWindow
    /// The view's host.
    let host: NSView
    /// The most main-queue turns a read waits for SwiftUI to draw the state it expects.
    static let turns = 200

    /// `view` hosted at Settings' width, its accessibility tree built.
    init(_ view: some View) async {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 1_000), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(CGSize(width: 640, height: 1_000))
        host.layoutSubtreeIfNeeded()
        SuiteDriverCommands.announced = false
        _ = await withCheckedContinuation { (done: CheckedContinuation<Int, Never>) in
            SuiteDriverCommands.prepare(NSApplication.shared) { done.resume(returning: $0) }
        }
        self.window = window
        self.host = host
    }

    /// The labels and values of the tree once `done` holds for them, or after `turns` main-queue turns.
    func labels(until done: ([String]) -> Bool) async -> [String] {
        var found = nodes().flatMap(\.labels)
        for _ in 0..<Self.turns where !done(found) {
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { turn.resume() }
            }
            host.layoutSubtreeIfNeeded()
            found = nodes().flatMap(\.labels)
        }
        return found
    }

    /// The drawn texts once `done` holds for them, or after `turns` main-queue turns.
    func staticTexts(until done: ([String]) -> Bool) async -> [String] {
        var found: [String] = []
        for _ in 0..<Self.turns {
            found = nodes().filter { $0.role == "AXStaticText" }.flatMap { [$0.value, $0.label] }.filter { !$0.isEmpty }
            if done(found) {
                break
            }
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { turn.resume() } }
            host.layoutSubtreeIfNeeded()
        }
        return found
    }

    /// Presses the button named `name` through its accessibility action, as VoiceOver does; whether it was found and
    /// pressed.
    func press(_ name: String) -> Bool {
        nodes().first { $0.role == "AXButton" && $0.labels.contains(name) }?.perform("AXPress") ?? false
    }

    /// Whether the button named `name` is enabled.
    func enabled(_ name: String) -> Bool {
        nodes().first { $0.role == "AXButton" && $0.labels.contains(name) }?.enabled ?? false
    }

    /// Sets the first secure field's value through Accessibility, as a password manager fills it; whether it took it.
    func setSecureField(to text: String) -> Bool {
        nodes().first { $0.subrole == "AXSecureTextField" }?.set("AXValue", to: text) ?? false
    }

    /// Closes the window.
    func close() {
        window.close()
    }

    /// Every element of the window's tree.
    private func nodes() -> [AccessibilityElement] {
        guard let start = AccessibilityElement(window) else {
            return []
        }
        var found: [AccessibilityElement] = []
        SuiteDriverCommands.walk([start], depth: 60) { node in
            found.append(node.element)
            return true
        }
        return found
    }
}
