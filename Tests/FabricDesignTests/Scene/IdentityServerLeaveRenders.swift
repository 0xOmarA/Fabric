import AppKit
import FabricPresentation
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The question before leaving an identity server that may find the account (A7, DESIGN 3.24.4), light and dark: its
/// title, the server, one checked box per address, Cancel and Continue. Pressed as VoiceOver presses it, Continue asks
/// to stop the checked addresses; a box unchecked first is left out; Cancel asks to stay.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityServerLeaveRenders {
    /// The sheet renders in Slack's dialog and its presses ask for exactly what the boxes say.
    @Test func leaveQuestionNamesEachAddressAndStopsTheCheckedOnes() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "identity-server-leave")
        var asked: [AccountFormAction] = []
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil,
            contacts: nil, password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false)
        let form = AccountFormModel(facts: facts) { asked.append($0) }
        let state = IdentityServerLeaveState(server: "id.example.org", addresses: ["noor@example.org", "447700900123"])
        let view = SettingsPaneViews.identityServerLeave(form, state)
        var outputs: [RenderOutput] = []
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            outputs.append(try SecurityRender.render(view, surface: "s24-sheets", state: "identity-server-leave", appearance: appearance, into: folder))
        }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()

        // Act
        let drawn = RenderedText.texts(in: outputs[0].sidecar) + SwiftUIElements.labels(in: host)
        let continued = SwiftUIElements.press(AccountFormCopy.continueTitle, in: host)
        await SwiftUIElements.mainQueueTurn()
        let phoneBox = Self.buttons(under: host).first { $0.accessibilityLabel() == L10n.identityServerLeaveStop(address: "447700900123") }
        phoneBox?.performClick(nil)
        await SwiftUIElements.mainQueueTurn()
        let continuedWithout = SwiftUIElements.press(AccountFormCopy.continueTitle, in: host)
        await SwiftUIElements.mainQueueTurn()
        let cancelled = SwiftUIElements.press(AccountFormCopy.cancel, in: host)
        await SwiftUIElements.mainQueueTurn()
        window.close()

        // Assert
        for words in [L10n.identityServerLeaveTitle(), L10n.identityServerLeaveBody(server: "id.example.org"),
                      L10n.identityServerLeaveStop(address: "noor@example.org"), L10n.identityServerLeaveStop(address: "447700900123")] {
            #expect(RenderedText.contains(words, in: drawn), "\(words) not drawn: \(drawn)")
        }
        #expect(continued && continuedWithout && cancelled)
        #expect(phoneBox != nil)
        #expect(
            asked == [
                .identityServer(.leave(stopping: ["noor@example.org", "447700900123"])), .identityServer(.leave(stopping: ["noor@example.org"])),
                .identityServer(.stay),
            ])
    }

    /// The buttons under `view`, depth first.
    static func buttons(under view: NSView) -> [NSButton] {
        view.subviews.flatMap { subview in [subview as? NSButton].compactMap(\.self) + buttons(under: subview) }
    }
}
