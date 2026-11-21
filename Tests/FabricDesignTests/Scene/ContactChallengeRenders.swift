import AppKit
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import SwiftUI
import Testing

@testable import FabricUI

/// The contact sheet's confirmed address, challenge context and retry stay in their original place.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ContactChallengeRenders {
    /// A code failure and a link failure show their own instructions and have different retry actions.
    @Test func contactFailuresKeepTheirOwnChallengeContext() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "contact-challenge")
        let account = SettingsAccount(
            key: try AccountKey(String(repeating: "a", count: 32)), userId: try UserId("@noor:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Noor Haddad", nameEditable: true, showOnline: true, shareTimeZone: nil,
            contacts: nil, password: nil, signOut: true, createAccount: false, signOutAll: false, deactivate: false)
        let address = "noor@example.org"
        let states: [(String, ContactSheetState, [String], Bool)] = [
            ("verifying-code", .verifying(.email, address: address), ["Enter the code sent to", "Verifying code…"], false),
            ("saving-code", .finishing(.email, address: address, via: .code), ["Code verified for", "Adding this address…"], false),
            ("retrying-add", .verifiedCode(.email, address: address, problem: "Unable to connect.", canRetry: true), ["Code verified for", "Unable to connect."], true),
            ("refused-add", .verifiedCode(.email, address: address, problem: "The server refused this address.", canRetry: false),
             ["Code verified for", "The server refused this address."], false),
            ("waiting-for-link", .confirming(.email, address: address, problem: "The link hasn't been opened."), ["Open the link in the email", "The link hasn't been opened."], false),
        ]
        var samples: [([String], [String], Bool, Bool)] = []

        // Act
        for (state, sheet, words, retry) in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let form = AccountFormModel(facts: facts) { _ in }
                form.showContactSheet(sheet)
                let controller = NSHostingController(rootView: AddContactSheet(model: form, server: facts.server))
                let window = FormsRenderFixtures.sheetWindow(controller)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                let size = controller.view.fittingSize
                window.setContentSize(size)
                let key = try RenderKey(surface: "s24-sheets", state: state, appearance: appearance, size: DesignSize(width: Int(size.width), height: Int(size.height.rounded(.up))))
                let render = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                let actual = RenderedText.texts(in: render.sidecar) + render.sidecar.views.compactMap { $0.accessibility?.label }
                samples.append((actual, words, retry, state != "waiting-for-link"))
                window.close()
            }
        }

        // Assert
        #expect(samples.count == states.count * 2)
        for (actual, expected, retry, isCode) in samples {
            #expect(expected.allSatisfy { RenderedText.contains($0, in: actual) })
            #expect(RenderedText.contains("Try Again", in: actual) == retry)
            #expect(RenderedText.contains("Open the link in the email", in: actual) != isCode)
            #expect(RenderedText.contains(address, in: actual) == isCode)
        }
    }
}
