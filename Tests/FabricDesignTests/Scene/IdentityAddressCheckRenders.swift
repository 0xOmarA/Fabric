import AppKit
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import SwiftUI
import Testing

@testable import FabricUI

/// Server Settings keeps the current identity server and its new address check in one row.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityAddressCheckRenders {
    /// Only the unreadable state offers a retry, under the unchanged select.
    @Test func addressCheckKeepsTheCurrentServerWithItsRetry() async throws {
        // Arrange
        DrawnTextReader.enable()
        let account = SettingsAccount(
            key: try AccountKey(String(repeating: "b", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor", nameEditable: false, showOnline: false,
            shareTimeZone: nil, contacts: nil, password: nil, signOut: false, createAccount: false, signOutAll: false, deactivate: false)
        var actions: [AccountFormAction] = []
        let form = AccountFormModel(facts: facts) { actions.append($0) }
        let server = "id.example.org"
        let pending = IdentityServerSection(model: form, facts: IdentityServerFacts(current: .server(server), suggestion: nil, addressCheck: .checking))
        let failed = IdentityServerSection(model: form, facts: IdentityServerFacts(current: .server(server), suggestion: nil, addressCheck: .unreadable))
        let folder = try DesignRenders.folder(named: "identity-address-check")
        let host = NSHostingView(rootView: failed.frame(width: 496))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 496, height: 420), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()

        // Act
        let outputs = try [RenderSet.a, .c].flatMap { set in
            try set.appearances.map { appearance in
                let check = try SecurityRender.render(
                    pending.frame(width: 496), surface: "c-identity-check", state: "reading", appearance: appearance, contrast: set.contrast, into: folder)
                let failure = try SecurityRender.render(
                    failed.frame(width: 496), surface: "c-identity-check", state: "read-failed", appearance: appearance, contrast: set.contrast, into: folder)
                return (RenderedText.texts(in: check.sidecar), RenderedText.texts(in: failure.sidecar))
            }
        }
        let retry = SwiftUIElements.press(AccountFormCopy.tryAgain, in: host)
        await SwiftUIElements.mainQueueTurn()
        window.close()

        // Assert
        #expect(retry && actions == [.identityServer(.retryAddressCheck)])
        for (checking, unreadable) in outputs {
            #expect(RenderedText.contains(server, in: checking) && RenderedText.contains(server, in: unreadable))
            #expect(RenderedText.contains(IdentityAddressCheckCopy.checking, in: checking))
            #expect(!RenderedText.contains(AccountFormCopy.tryAgain, in: checking))
            #expect(RenderedText.contains(IdentityAddressCheckCopy.unreadable, in: unreadable))
        }
    }
}
