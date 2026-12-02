import AppKit
import FabricAccount
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import SwiftUI
import Testing

/// The compact account consents use the same close availability in their fitted header and footer.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountDepartureRenders {
    /// Signs of progress remain while a consent is held, and only an available header Close sends an action.
    @Test func departureKeepsItsCompactMeasureAndRealCloseGate() async throws {
        // Arrange
        DrawnTextReader.enable()
        let account = SettingsAccount(
            key: try AccountKey(String(repeating: "c", count: 32)), userId: try UserId("@sender:example.org"), displayName: nil, access: .member)
        let facts = AccountFormFacts(
            account: account, server: "example.org", displayName: "Sender", nameEditable: true, showOnline: true, shareTimeZone: nil, contacts: nil,
            password: .change, signOut: true, createAccount: false, signOutAll: true, deactivate: true)
        let warning = "These room keys do not have a backup."
        let offered = DepartureConsentFacts(action: .signOutOfAllDevices, user: account.userId.rawValue, offersErasure: false, keysAtRisk: warning)
        let states: [(String, DepartureSheetState, String, String)] = [
            ("consent", .asking(offered), L10n.departureSignOutAllTitle(), warning),
            ("held", .running(.signOutOfAllDevices, cancellable: false), "Signing Out of All Devices…", L10n.departureSigningOut()),
            ("sending", .running(.deactivate, cancellable: true), "Deactivating Account…", L10n.departureDeactivating()),
            ("queued", .outcome(.deactivate, [L10n.departureQueuedDeactivate(user: account.userId.rawValue)], cancelRequest: true),
             "Request Queued", L10n.departureQueuedDeactivate(user: account.userId.rawValue)),
            ("success", .outcome(.deactivate, [L10n.departureDeactivated()], cancelRequest: false, title: "Account Deactivated"),
             "Account Deactivated", L10n.departureDeactivated()),
            ("unknown", .outcome(.deactivate, [L10n.departureUnconfirmedDeactivation()], cancelRequest: false, title: "Request Outcome Unconfirmed"),
             "Request Outcome Unconfirmed", L10n.departureUnconfirmedDeactivation()),
            ("refused", .outcome(.deactivate, [L10n.departureFailed(server: "example.org")], cancelRequest: false),
             "Request Couldn’t Be Completed", L10n.departureFailed(server: "example.org")),
        ]
        let folder = try DesignRenders.folder(named: "account-departure")
        var warned: [(RenderOutput, String, String)] = []
        var actions: [AccountFormAction] = []

        // Act
        for (name, state, title, sentence) in states {
            let model = AccountFormModel(facts: facts) { actions.append($0) }
            model.showDepartureSheet(state)
            let view = AccountDepartureSheet(model: model)
            for set in [RenderSet.a, .c] {
                for appearance in set.appearances {
                    let output = try SecurityRender.render(
                        view, surface: "c-account-departure", state: name, appearance: appearance, contrast: set.contrast, into: folder)
                    warned.append((output, title, sentence))
                }
            }
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.setFrameSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            _ = SwiftUIElements.press("Close", in: host)
            await SwiftUIElements.mainQueueTurn()
            window.close()
        }

        // Assert
        #expect(warned.count == states.count * 4)
        #expect(actions == Array(repeating: .closeDepartureSheet, count: states.count - 1))
        for (output, title, sentence) in warned {
            #expect(output.sidecar.render.size.width == 480, "as wide as the window's Sign Out question (B-78)")
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(title, in: lines))
            #expect(RenderedText.contains(sentence, in: lines))
            if output.png.lastPathComponent.contains("consent") {
                let cancel = lines.lastIndex(of: L10n.departureCancel())
                let action = lines.lastIndex(of: L10n.departureSignOutAllButton())
                #expect(cancel != nil && action != nil && cancel! < action!, "Cancel leads (B-78): \(lines)")
            }
        }
    }
}
