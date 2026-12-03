import AppKit
import FabricPresentation
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
@testable import FabricUI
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
        let view = IdentityServerLeaveSheet(model: form, state: state)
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

    /// A running stop blocks all dismissal paths and a refused stop only retries the still-findable address.
    @Test func continuingALeaveNeverRepeatsACompletedAddress() async throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "identity-server-leave")
        let account = SettingsAccount(key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil,
            contacts: nil, password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false)
        let first = "noor@example.org"
        let second = "447700900123"
        let state = IdentityServerLeaveState(server: "id.example.org", addresses: [first, second], stopped: [first], stopping: true)
        var partial = state
        partial.stopping = false
        partial.problem = "The remaining address could not be stopped."
        var actions: [AccountFormAction] = []
        let form = AccountFormModel(facts: facts) { actions.append($0) }
        let busy = IdentityServerLeaveSheet(model: form, state: state)
        let after = IdentityServerLeaveSheet(model: form, state: partial)
        var sampled: [([String], [String])] = []

        // Act
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            let pendingRender = try SecurityRender.render(busy, surface: "s24-sheets", state: "leaving-pending", appearance: appearance, into: folder)
            let partialRender = try SecurityRender.render(after, surface: "s24-sheets", state: "leaving-partial", appearance: appearance, into: folder)
            sampled.append((RenderedText.texts(in: pendingRender.sidecar), RenderedText.texts(in: partialRender.sidecar)))
            let host = NSHostingView(rootView: busy)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            _ = SwiftUIElements.press("Close", in: host)
            _ = SwiftUIElements.press(AccountFormCopy.cancel, in: host)
            _ = SwiftUIElements.press(AccountFormCopy.continueTitle, in: host)
            await SwiftUIElements.mainQueueTurn()
            host.rootView = after
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            _ = SwiftUIElements.press(AccountFormCopy.continueTitle, in: host)
            await SwiftUIElements.mainQueueTurn()
            window.close()
        }

        // Assert
        let retry = AccountFormAction.identityServer(.leave(stopping: [second]))
        #expect(actions == [retry, retry])
        for (busyWords, partialWords) in sampled {
            #expect(RenderedText.contains("Stopping discovery…", in: busyWords))
            #expect(RenderedText.contains("Discovery stopped for \(first).", in: partialWords))
            #expect(RenderedText.contains("The remaining address could not be stopped.", in: partialWords))
            #expect(!RenderedText.contains(L10n.identityServerLeaveStop(address: first), in: partialWords))
        }
    }

    /// The buttons under `view`, depth first.
    static func buttons(under view: NSView) -> [NSButton] {
        view.subviews.flatMap { subview in [subview as? NSButton].compactMap(\.self) + buttons(under: subview) }
    }
}
